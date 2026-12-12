package app.xiangyue.phase.files

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

class DownloadFileSaverTest {
    @Test
    fun normalizesFileNameAndPreservesChineseAndExtension() {
        assertEquals(
            "旅行计划-20261213-021500.md",
            DownloadFileSaver.normalizeFileName("旅行计划-20261213-021500.md"),
        )
        assertEquals(
            "a_b_c.json",
            DownloadFileSaver.normalizeFileName("../nested/a:b*c.json"),
        )
        assertEquals(
            "fallback.md",
            DownloadFileSaver.normalizeFileName("   ...  ", fallbackName = "fallback.md"),
        )
    }

    @Test
    fun truncatesLongUtf8StemWhileKeepingExtension() {
        val longChinese = "会话标题".repeat(40) + ".json"
        val normalized = DownloadFileSaver.normalizeFileName(longChinese)
        assertTrue(normalized.endsWith(".json"))
        assertTrue(normalized.toByteArray(Charsets.UTF_8).size <= 200)
    }

    @Test
    fun resolvesMediaStoreMimeUsingPlatformLookupOrOctetStreamFallback() {
        assertEquals(
            "application/json",
            DownloadFileSaver.resolveMediaStoreMimeType(
                rawMime = "application/json",
                displayName = "chat.json",
                platformMimeLookup = { if (it == "json") "application/json" else null },
            ),
        )
        assertEquals(
            "text/markdown",
            DownloadFileSaver.resolveMediaStoreMimeType(
                rawMime = "text/markdown",
                displayName = "chat.md",
                platformMimeLookup = { if (it == "md") "text/markdown" else null },
            ),
        )
        assertEquals(
            "application/octet-stream",
            DownloadFileSaver.resolveMediaStoreMimeType(
                rawMime = "text/markdown",
                displayName = "chat.md",
                platformMimeLookup = { null },
            ),
        )
    }

    @Test
    fun formatsRelativeDownloadPathCleanly() {
        assertEquals(
            "Download/chat.md",
            DownloadFileSaver.formatRelativeDownloadPath("Download/", "chat.md"),
        )
        assertEquals(
            "Download/chat.json",
            DownloadFileSaver.formatRelativeDownloadPath(null, "chat.json"),
        )
        assertEquals(
            "Download/Phase/chat.md",
            DownloadFileSaver.formatRelativeDownloadPath("/Download/Phase/", "chat.md"),
        )
    }

    @Test
    fun allocatesUniqueFileNameWhenTargetAlreadyExists() {
        val tempDir = Files.createTempDirectory("phase_download_saver_test").toFile()
        try {
            val first = DownloadFileSaver.nextUniqueFile(tempDir, "会话-20261213.md")
            assertEquals("会话-20261213.md", first.name)
            first.writeText("first")

            val second = DownloadFileSaver.nextUniqueFile(tempDir, "会话-20261213.md")
            assertEquals("会话-20261213_1.md", second.name)
            second.writeText("second")

            val third = DownloadFileSaver.nextUniqueFile(tempDir, "会话-20261213.md")
            assertEquals("会话-20261213_2.md", third.name)
        } finally {
            tempDir.deleteRecursively()
        }
    }
}
