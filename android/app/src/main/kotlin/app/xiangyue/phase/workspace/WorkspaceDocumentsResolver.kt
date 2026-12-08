package app.xiangyue.phase.workspace

import java.io.File
import java.io.FileNotFoundException

/**
 * Pure filesystem sandbox & document ID resolver for Android SAF [PhaseWorkspaceDocumentsProvider].
 *
 * Security boundaries:
 * - Exposes ONLY `projects`, `sessions`, and `shared` roots (never databases, keystores,
 *   Ubuntu system directories, or MCP/SSH credentials).
 * - Enforces canonical path containment with trailing [File.separator] to prevent prefix confusion
 *   (e.g. `/a` vs `/ab`) and symlink escape.
 * - Rejects traversal segments (`.`, `..`, `/`, `\`, NUL) in document IDs and display names.
 */
class WorkspaceDocumentsResolver(
    private val linuxRoot: File,
    private val sharedExchangeDir: File,
) {
    data class RootSpec(
        val rootId: String,
        val title: String,
        val summary: String,
        val directory: File,
    )

    companion object {
        const val ROOT_PROJECTS = "phase_projects"
        const val ROOT_SESSIONS = "phase_sessions"
        const val ROOT_SHARED = "phase_shared"
    }

    fun roots(): List<RootSpec> = listOf(
        RootSpec(
            rootId = ROOT_PROJECTS,
            title = "相月 · 项目工作区",
            summary = "项目工作区文件",
            directory = UbuntuFilesystemLayout.projects(linuxRoot),
        ),
        RootSpec(
            rootId = ROOT_SESSIONS,
            title = "相月 · 会话工作区",
            summary = "会话工作区文件",
            directory = UbuntuFilesystemLayout.sessions(linuxRoot),
        ),
        RootSpec(
            rootId = ROOT_SHARED,
            title = "相月 · 跨端共享目录",
            summary = "应用内外共享交换目录",
            directory = sharedExchangeDir,
        ),
    )

    fun rootById(rootId: String): RootSpec? = roots().firstOrNull { it.rootId == rootId }

    fun ensureRootDirectory(rootId: String): File {
        val spec = rootById(rootId) ?: throw FileNotFoundException("Unknown root: $rootId")
        if (!spec.directory.exists()) {
            spec.directory.mkdirs()
        }
        return spec.directory.canonicalFile
    }

    fun rootIdOf(documentId: String): String {
        val slash = documentId.indexOf('/')
        return if (slash < 0) documentId else documentId.substring(0, slash)
    }

    fun isRootDocument(documentId: String): Boolean = rootById(documentId) != null

    /** Resolves an existing or non-existing document ID while enforcing canonical root confinement. */
    fun resolveDocument(documentId: String, requireExists: Boolean = true): File {
        if (documentId.isEmpty() || documentId.contains('\u0000') || documentId.contains('\\')) {
            throw SecurityException("Invalid documentId")
        }
        val slash = documentId.indexOf('/')
        val rootId = if (slash < 0) documentId else documentId.substring(0, slash)
        val rootCanonical = ensureRootDirectory(rootId)
        if (slash < 0) {
            return rootCanonical
        }
        val rel = documentId.substring(slash + 1)
        if (rel.isEmpty()) {
            throw SecurityException("Empty relative path in documentId")
        }
        val segments = rel.split('/')
        for (segment in segments) {
            if (!isValidSegment(segment)) {
                throw SecurityException("Unsafe path segment in documentId")
            }
        }
        val candidate = segments.fold(rootCanonical) { acc, seg -> File(acc, seg) }
        val canonical = candidate.canonicalFile
        verifyWithinRoot(rootCanonical, canonical)
        if (requireExists && !canonical.exists()) {
            throw FileNotFoundException("Document does not exist: $documentId")
        }
        return canonical
    }

    /** Builds a canonical document ID for [file] under [rootId]. */
    fun documentIdFor(rootId: String, file: File): String {
        val rootCanonical = ensureRootDirectory(rootId)
        val canonical = file.canonicalFile
        verifyWithinRoot(rootCanonical, canonical)
        if (canonical == rootCanonical) return rootId
        val rel = canonical.path.substring(rootCanonical.path.length + 1)
            .replace(File.separatorChar, '/')
        return "$rootId/$rel"
    }

    /** Resolves parent document ID, or null if [documentId] is itself a root. */
    fun parentDocumentId(documentId: String): String? {
        val slash = documentId.lastIndexOf('/')
        return if (slash < 0) null else documentId.substring(0, slash)
    }

    /** Validates and allocates a non-colliding file target for SAF `createDocument`. */
    fun resolveCreateTarget(parentDocumentId: String, displayName: String): Pair<File, String> {
        val rootId = rootIdOf(parentDocumentId)
        val rootCanonical = ensureRootDirectory(rootId)
        val parentDir = resolveDocument(parentDocumentId, requireExists = true)
        if (!parentDir.isDirectory) {
            throw IllegalArgumentException("Parent is not a directory")
        }
        val cleanName = sanitizeDisplayName(displayName)
        var target = File(parentDir, cleanName)
        var index = 1
        while (target.exists()) {
            val dot = cleanName.lastIndexOf('.')
            val numbered = if (dot > 0) {
                "${cleanName.substring(0, dot)} ($index)${cleanName.substring(dot)}"
            } else {
                "$cleanName ($index)"
            }
            target = File(parentDir, numbered)
            index++
            if (index > 1000) throw IllegalStateException("Too many name collisions")
        }
        verifyWithinRoot(rootCanonical, target.canonicalFile)
        val newDocId = documentIdFor(rootId, target)
        return target to newDocId
    }

    /** Resolves a non-root document literally (canonical parent + un-dereferenced leaf). */
    fun resolveLiteralDocument(documentId: String): File {
        if (isRootDocument(documentId)) {
            throw SecurityException("Cannot access root directory as literal entry")
        }
        val parentId = parentDocumentId(documentId)
            ?: throw SecurityException("Cannot access root directory as literal entry")
        val leafName = documentId.substringAfterLast('/')
        if (!isValidSegment(leafName)) {
            throw SecurityException("Unsafe path segment in documentId")
        }
        val rootId = rootIdOf(documentId)
        val rootCanonical = ensureRootDirectory(rootId)
        val parentCanonical = resolveDocument(parentId, requireExists = true)
        verifyWithinRoot(rootCanonical, parentCanonical)
        val literal = File(parentCanonical, leafName)
        val isSymlink = runCatching { literal.canonicalPath != literal.path }.getOrDefault(true)
        if (!isSymlink && !literal.exists()) {
            throw FileNotFoundException("Document does not exist: $documentId")
        }
        return literal
    }

    /** Validates a rename target inside the same parent directory without following leaf symlinks. */
    fun resolveRenameTarget(documentId: String, newDisplayName: String): Pair<File, String> {
        if (isRootDocument(documentId)) {
            throw SecurityException("Cannot rename root directory")
        }
        val rootId = rootIdOf(documentId)
        val rootCanonical = ensureRootDirectory(rootId)
        val source = resolveLiteralDocument(documentId)
        val parentDir = source.parentFile?.canonicalFile
            ?: throw SecurityException("Missing parent directory")
        verifyWithinRoot(rootCanonical, parentDir)
        val cleanName = sanitizeDisplayName(newDisplayName)
        val target = File(parentDir, cleanName)
        verifyWithinRoot(rootCanonical, target.canonicalFile)
        val targetIsSymlink = runCatching { target.canonicalPath != target.path }.getOrDefault(true)
        if (target.exists() || targetIsSymlink) {
            throw IllegalArgumentException("Destination already exists")
        }
        val newDocId = documentIdFor(rootId, target)
        return target to newDocId
    }

    /** Checks whether [documentId] is a strict descendant of [parentDocumentId] in the same root. */
    fun isChildDocument(parentDocumentId: String, documentId: String): Boolean {
        if (rootIdOf(parentDocumentId) != rootIdOf(documentId)) return false
        return runCatching {
            val parent = resolveDocument(parentDocumentId, requireExists = false)
            val child = resolveDocument(documentId, requireExists = false)
            child.path.startsWith(parent.path + File.separator)
        }.getOrDefault(false)
    }

    /**
     * Deletes a file or recursively deletes a directory inside the sandbox.
     * Never deletes root directories and never follows symlinks while recursing.
     */
    fun deleteDocument(documentId: String): Boolean {
        if (isRootDocument(documentId)) {
            throw SecurityException("Cannot delete root directory")
        }
        val parentId = parentDocumentId(documentId)
            ?: throw SecurityException("Cannot delete root directory")
        val leafName = documentId.substringAfterLast('/')
        if (!isValidSegment(leafName)) {
            throw SecurityException("Unsafe path segment in documentId")
        }
        val rootId = rootIdOf(documentId)
        val rootCanonical = ensureRootDirectory(rootId)
        val parentCanonical = resolveDocument(parentId, requireExists = true)
        verifyWithinRoot(rootCanonical, parentCanonical)
        val literal = File(parentCanonical, leafName)
        val isSymlink = runCatching { literal.canonicalPath != literal.path }.getOrDefault(true)
        if (!isSymlink && !literal.exists()) {
            throw FileNotFoundException("Document does not exist: $documentId")
        }
        return deleteTreeNoFollow(rootCanonical, literal)
    }

    private fun deleteTreeNoFollow(rootCanonical: File, entry: File): Boolean {
        val parentCanonical = entry.parentFile?.canonicalFile ?: return false
        verifyWithinRoot(rootCanonical, parentCanonical)
        val literal = File(parentCanonical, entry.name)
        val isSymlink = runCatching { literal.canonicalPath != literal.path }.getOrDefault(true)
        if (isSymlink || !literal.isDirectory) {
            return literal.delete()
        }
        val children = literal.listFiles() ?: emptyArray()
        for (child in children) {
            if (!deleteTreeNoFollow(rootCanonical, child)) {
                return false
            }
        }
        return literal.delete()
    }

    fun sanitizeDisplayName(displayName: String): String {
        val trimmed = displayName.trim()
        if (!isValidSegment(trimmed) || trimmed.length > 255) {
            throw SecurityException("Invalid displayName")
        }
        return trimmed
    }

    private fun isValidSegment(segment: String): Boolean =
        segment.isNotEmpty() &&
            segment != "." &&
            segment != ".." &&
            !segment.contains('/') &&
            !segment.contains('\\') &&
            !segment.contains('\u0000')

    private fun verifyWithinRoot(rootCanonical: File, targetCanonical: File) {
        val rootPath = rootCanonical.path
        val targetPath = targetCanonical.path
        if (targetPath != rootPath && !targetPath.startsWith(rootPath + File.separator)) {
            throw SecurityException("Path escapes workspace root")
        }
    }

    fun mimeTypeFor(file: File): String {
        if (file.isDirectory) return "vnd.android.document/directory"
        return when (file.extension.lowercase()) {
            "txt", "log", "env", "ini", "conf", "toml" -> "text/plain"
            "md", "markdown" -> "text/markdown"
            "json" -> "application/json"
            "yaml", "yml" -> "application/yaml"
            "xml" -> "application/xml"
            "html", "htm" -> "text/html"
            "css" -> "text/css"
            "js", "mjs", "cjs" -> "text/javascript"
            "ts", "tsx" -> "text/typescript"
            "dart", "kt", "java", "py", "sh", "c", "h", "cpp", "rs", "go" -> "text/plain"
            "csv" -> "text/csv"
            "pdf" -> "application/pdf"
            "png" -> "image/png"
            "jpg", "jpeg" -> "image/jpeg"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            "svg" -> "image/svg+xml"
            "zip", "tar", "gz" -> "application/zip"
            else -> "application/octet-stream"
        }
    }
}
