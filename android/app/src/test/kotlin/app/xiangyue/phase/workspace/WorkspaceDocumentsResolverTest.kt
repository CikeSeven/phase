package app.xiangyue.phase.workspace

import java.io.File
import java.io.FileNotFoundException
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class WorkspaceDocumentsResolverTest {
    private fun withSandbox(block: (File, File, WorkspaceDocumentsResolver) -> Unit) {
        val base = Files.createTempDirectory("phase-saf-test").toFile().canonicalFile
        val linuxRoot = File(base, "linux").apply { mkdirs() }
        val sharedDir = File(base, "shared").apply { mkdirs() }
        try {
            block(base, linuxRoot, WorkspaceDocumentsResolver(linuxRoot, sharedDir))
        } finally {
            base.deleteRecursively()
        }
    }

    @Test
    fun exposesOnlyThreeAllowedRootsAndRejectsUnknownRoots() = withSandbox { _, _, resolver ->
        val rootIds = resolver.roots().map { it.rootId }
        assertEquals(
            listOf(
                WorkspaceDocumentsResolver.ROOT_PROJECTS,
                WorkspaceDocumentsResolver.ROOT_SESSIONS,
                WorkspaceDocumentsResolver.ROOT_SHARED,
            ),
            rootIds,
        )
        assertTrue(resolver.isRootDocument(WorkspaceDocumentsResolver.ROOT_PROJECTS))
        assertFalse(resolver.isRootDocument("phase_projects/p1"))
        assertThrows(FileNotFoundException::class.java) {
            resolver.resolveDocument("databases/phase.sqlite")
        }
    }

    @Test
    fun enforcesCanonicalContainmentAndBlocksTraversalAndPrefixAttacks() = withSandbox { base, _, resolver ->
        val projectsDir = resolver.ensureRootDirectory(WorkspaceDocumentsResolver.ROOT_PROJECTS)
        val projectFile = File(File(projectsDir, "p1").apply { mkdirs() }, "readme.md").apply {
            writeText("hello")
        }

        val resolved = resolver.resolveDocument("phase_projects/p1/readme.md")
        assertEquals(projectFile.canonicalFile, resolved)
        assertEquals(
            "phase_projects/p1/readme.md",
            resolver.documentIdFor(WorkspaceDocumentsResolver.ROOT_PROJECTS, projectFile),
        )

        // Prefix confusion: sibling directory sharing prefix with projects root
        val siblingPrefixDir = File(projectsDir.parentFile, "${projectsDir.name}_evil").apply { mkdirs() }
        val evilFile = File(siblingPrefixDir, "secret.txt").apply { writeText("secret") }
        assertThrows(SecurityException::class.java) {
            resolver.documentIdFor(WorkspaceDocumentsResolver.ROOT_PROJECTS, evilFile)
        }

        // Traversal segments & NUL/backslash
        for (bad in listOf(
            "phase_projects/../sessions",
            "phase_projects/./a",
            "phase_projects/a\\b",
            "phase_projects/a\u0000b",
            "phase_projects/",
        )) {
            assertThrows(SecurityException::class.java) {
                resolver.resolveDocument(bad, requireExists = false)
            }
        }

        // Symlink escaping outside root
        val outside = File(base, "outside.txt").apply { writeText("outside") }
        val escapeLink = File(projectsDir, "escape.txt")
        Files.createSymbolicLink(escapeLink.toPath(), outside.toPath())
        assertThrows(SecurityException::class.java) {
            resolver.resolveDocument("phase_projects/escape.txt")
        }
    }

    @Test
    fun createAndRenameValidateNamesAndDeduplicateCollisions() = withSandbox { _, _, resolver ->
        val sharedRoot = resolver.ensureRootDirectory(WorkspaceDocumentsResolver.ROOT_SHARED)
        val (firstFile, firstId) = resolver.resolveCreateTarget(
            WorkspaceDocumentsResolver.ROOT_SHARED,
            "note.md",
        )
        assertEquals("phase_shared/note.md", firstId)
        firstFile.writeText("v1")

        val (secondFile, secondId) = resolver.resolveCreateTarget(
            WorkspaceDocumentsResolver.ROOT_SHARED,
            "note.md",
        )
        assertEquals("phase_shared/note (1).md", secondId)
        secondFile.writeText("v2")

        val (renamed, renamedId) = resolver.resolveRenameTarget(secondId, "renamed.md")
        assertEquals("phase_shared/renamed.md", renamedId)
        assertTrue(secondFile.renameTo(renamed))

        assertThrows(IllegalArgumentException::class.java) {
            resolver.resolveRenameTarget(renamedId, "note.md")
        }
        assertThrows(SecurityException::class.java) {
            resolver.resolveRenameTarget(WorkspaceDocumentsResolver.ROOT_SHARED, "other")
        }
        for (badName in listOf("", ".", "..", "a/b", "a\\b", "bad\u0000name")) {
            assertThrows(SecurityException::class.java) {
                resolver.resolveCreateTarget(WorkspaceDocumentsResolver.ROOT_SHARED, badName)
            }
        }
        assertTrue(File(sharedRoot, "renamed.md").exists())
    }

    @Test
    fun deleteDocumentBlocksRootsAndNeverFollowsSymlinks() = withSandbox { _, _, resolver ->
        val projectsDir = resolver.ensureRootDirectory(WorkspaceDocumentsResolver.ROOT_PROJECTS)
        val importantDir = File(projectsDir, "important").apply { mkdirs() }
        val importantFile = File(importantDir, "keep.txt").apply { writeText("precious") }

        val workDir = File(projectsDir, "work").apply { mkdirs() }
        val nestedLink = File(workDir, "link_to_important")
        Files.createSymbolicLink(nestedLink.toPath(), importantDir.toPath())

        val topLevelLink = File(projectsDir, "top_link")
        Files.createSymbolicLink(topLevelLink.toPath(), importantDir.toPath())

        // Cannot delete root
        assertThrows(SecurityException::class.java) {
            resolver.deleteDocument(WorkspaceDocumentsResolver.ROOT_PROJECTS)
        }

        // Deleting a top-level symlink unlinks ONLY the link, preserving target dir & file
        assertTrue(resolver.deleteDocument("phase_projects/top_link"))
        assertFalse(Files.isSymbolicLink(topLevelLink.toPath()))
        assertTrue(importantFile.exists())

        // Deleting a directory containing a symlink unlinks the symlink without recursing into target
        assertTrue(resolver.deleteDocument("phase_projects/work"))
        assertFalse(workDir.exists())
        assertTrue(importantFile.exists())
        assertEquals("precious", importantFile.readText())
    }

    @Test
    fun checksChildRelationshipsAndMimeTypes() = withSandbox { _, _, resolver ->
        val sharedRoot = resolver.ensureRootDirectory(WorkspaceDocumentsResolver.ROOT_SHARED)
        val subDir = File(sharedRoot, "sub").apply { mkdirs() }
        val mdFile = File(subDir, "doc.md").apply { writeText("# title") }
        val binFile = File(subDir, "raw.xyz").apply { writeBytes(byteArrayOf(1, 2, 3)) }

        assertTrue(resolver.isChildDocument("phase_shared", "phase_shared/sub/doc.md"))
        assertTrue(resolver.isChildDocument("phase_shared/sub", "phase_shared/sub/doc.md"))
        assertFalse(resolver.isChildDocument("phase_projects", "phase_shared/sub/doc.md"))
        assertFalse(resolver.isChildDocument("phase_shared/sub", "phase_shared"))

        assertEquals("vnd.android.document/directory", resolver.mimeTypeFor(subDir))
        assertEquals("text/markdown", resolver.mimeTypeFor(mdFile))
        assertEquals("application/octet-stream", resolver.mimeTypeFor(binFile))
        assertEquals("application/json", resolver.mimeTypeFor(File(subDir, "a.json")))
        assertEquals("text/plain", resolver.mimeTypeFor(File(subDir, "main.dart")))
    }
}
