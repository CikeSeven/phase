package app.xiangyue.phase.workspace

import android.database.Cursor
import android.database.MatrixCursor
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.DocumentsContract.Root
import android.provider.DocumentsProvider
import app.xiangyue.phase.R
import java.io.File
import java.io.FileNotFoundException

/**
 * Android Storage Access Framework (SAF) [DocumentsProvider] exposing Phase's
 * managed workspaces (`projects`, `sessions`, and `shared`) to external file managers
 * and editors without requiring root permissions.
 */
class PhaseWorkspaceDocumentsProvider : DocumentsProvider() {
    companion object {
        private val DEFAULT_ROOT_PROJECTION = arrayOf(
            Root.COLUMN_ROOT_ID,
            Root.COLUMN_MIME_TYPES,
            Root.COLUMN_FLAGS,
            Root.COLUMN_ICON,
            Root.COLUMN_TITLE,
            Root.COLUMN_SUMMARY,
            Root.COLUMN_DOCUMENT_ID,
            Root.COLUMN_AVAILABLE_BYTES,
        )

        private val DEFAULT_DOCUMENT_PROJECTION = arrayOf(
            Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_MIME_TYPE,
            Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_LAST_MODIFIED,
            Document.COLUMN_FLAGS,
            Document.COLUMN_SIZE,
        )
    }

    private lateinit var resolver: WorkspaceDocumentsResolver

    override fun onCreate(): Boolean {
        val ctx = context ?: return false
        val linuxRoot = File(ctx.noBackupFilesDir, "linux").apply { mkdirs() }.canonicalFile
        val sharedExchangeDir = File(
            ctx.getExternalFilesDir(null) ?: File(ctx.noBackupFilesDir, "shared"),
            "shared",
        ).apply { mkdirs() }.canonicalFile
        resolver = WorkspaceDocumentsResolver(linuxRoot, sharedExchangeDir)
        return true
    }

    private fun authority(): String = "${context!!.packageName}.documents"

    private fun notifyDocumentTreeChanged(documentId: String) {
        val ctx = context ?: return
        val auth = authority()
        val parentId = resolver.parentDocumentId(documentId) ?: documentId
        ctx.contentResolver.notifyChange(
            DocumentsContract.buildChildDocumentsUri(auth, parentId),
            null,
        )
        ctx.contentResolver.notifyChange(
            DocumentsContract.buildDocumentUri(auth, documentId),
            null,
        )
    }

    override fun queryRoots(projection: Array<out String>?): Cursor {
        val result = MatrixCursor(projection ?: DEFAULT_ROOT_PROJECTION)
        for (spec in resolver.roots()) {
            val dir = resolver.ensureRootDirectory(spec.rootId)
            val row = result.newRow()
            row.add(Root.COLUMN_ROOT_ID, spec.rootId)
            row.add(Root.COLUMN_DOCUMENT_ID, spec.rootId)
            row.add(Root.COLUMN_TITLE, spec.title)
            row.add(Root.COLUMN_SUMMARY, spec.summary)
            row.add(
                Root.COLUMN_FLAGS,
                Root.FLAG_LOCAL_ONLY or
                    Root.FLAG_SUPPORTS_CREATE or
                    Root.FLAG_SUPPORTS_IS_CHILD,
            )
            row.add(Root.COLUMN_MIME_TYPES, "*/*")
            row.add(Root.COLUMN_AVAILABLE_BYTES, dir.usableSpace)
            row.add(Root.COLUMN_ICON, R.mipmap.ic_launcher)
        }
        return result
    }

    override fun queryDocument(documentId: String, projection: Array<out String>?): Cursor {
        val result = MatrixCursor(projection ?: DEFAULT_DOCUMENT_PROJECTION)
        val file = resolver.resolveDocument(documentId, requireExists = true)
        includeFile(result, documentId, file)
        return result
    }

    override fun queryChildDocuments(
        parentDocumentId: String,
        projection: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val result = MatrixCursor(projection ?: DEFAULT_DOCUMENT_PROJECTION)
        val parentDir = resolver.resolveDocument(parentDocumentId, requireExists = true)
        if (!parentDir.isDirectory) return result
        val rootId = resolver.rootIdOf(parentDocumentId)
        val children = parentDir.listFiles()?.sortedWith(
            compareBy<File> { !it.isDirectory }.thenBy { it.name.lowercase() },
        ) ?: emptyList()
        for (child in children) {
            val childDocId = runCatching { resolver.documentIdFor(rootId, child) }.getOrNull()
                ?: continue
            includeFile(result, childDocId, child)
        }
        context?.contentResolver?.let { cr ->
            result.setNotificationUri(
                cr,
                DocumentsContract.buildChildDocumentsUri(authority(), parentDocumentId),
            )
        }
        return result
    }

    override fun isChildDocument(parentDocumentId: String?, documentId: String?): Boolean {
        if (parentDocumentId == null || documentId == null) return false
        return resolver.isChildDocument(parentDocumentId, documentId)
    }

    override fun openDocument(
        documentId: String,
        mode: String,
        signal: CancellationSignal?,
    ): ParcelFileDescriptor {
        val file = resolver.resolveDocument(documentId, requireExists = true)
        if (file.isDirectory) {
            throw FileNotFoundException("Cannot open directory as stream")
        }
        val accessMode = ParcelFileDescriptor.parseMode(mode)
        return ParcelFileDescriptor.open(file, accessMode)
    }

    override fun createDocument(
        parentDocumentId: String,
        mimeType: String,
        displayName: String,
    ): String {
        val (target, newDocId) = resolver.resolveCreateTarget(parentDocumentId, displayName)
        val created = if (mimeType == Document.MIME_TYPE_DIR) {
            target.mkdir()
        } else {
            target.createNewFile()
        }
        if (!created) {
            throw FileNotFoundException("Failed to create document: $displayName")
        }
        notifyDocumentTreeChanged(newDocId)
        return newDocId
    }

    override fun renameDocument(documentId: String, displayName: String): String {
        val source = resolver.resolveLiteralDocument(documentId)
        val (target, newDocId) = resolver.resolveRenameTarget(documentId, displayName)
        if (!source.renameTo(target)) {
            throw FileNotFoundException("Failed to rename document")
        }
        notifyDocumentTreeChanged(documentId)
        notifyDocumentTreeChanged(newDocId)
        return newDocId
    }

    override fun deleteDocument(documentId: String) {
        if (!resolver.deleteDocument(documentId)) {
            throw FileNotFoundException("Failed to delete document")
        }
        notifyDocumentTreeChanged(documentId)
    }

    private fun includeFile(cursor: MatrixCursor, documentId: String, file: File) {
        val isRoot = resolver.isRootDocument(documentId)
        val rootSpec = if (isRoot) resolver.rootById(documentId) else null
        var flags = 0
        if (file.isDirectory) {
            if (file.canWrite()) {
                flags = flags or Document.FLAG_DIR_SUPPORTS_CREATE
            }
        } else if (file.canWrite()) {
            flags = flags or Document.FLAG_SUPPORTS_WRITE
        }
        if (!isRoot && file.parentFile?.canWrite() == true) {
            flags = flags or Document.FLAG_SUPPORTS_DELETE or Document.FLAG_SUPPORTS_RENAME
        }
        val row = cursor.newRow()
        row.add(Document.COLUMN_DOCUMENT_ID, documentId)
        row.add(Document.COLUMN_DISPLAY_NAME, rootSpec?.title ?: file.name)
        row.add(Document.COLUMN_SIZE, if (file.isDirectory) 0L else file.length())
        row.add(Document.COLUMN_MIME_TYPE, resolver.mimeTypeFor(file))
        row.add(Document.COLUMN_LAST_MODIFIED, file.lastModified())
        row.add(Document.COLUMN_FLAGS, flags)
    }
}
