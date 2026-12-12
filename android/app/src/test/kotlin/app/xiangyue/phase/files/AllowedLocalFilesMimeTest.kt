package app.xiangyue.phase.files

import org.junit.Assert.assertEquals
import org.junit.Test

class AllowedLocalFilesMimeTest {
    @Test
    fun resolvesVideoImageAndArchiveMimeTypesFromExtension() {
        assertEquals(
            "video/mp4",
            AllowedLocalFiles.resolveMimeType(null, "Still-in-motion_Play.mp4", "fallback"),
        )
        assertEquals(
            "video/x-matroska",
            AllowedLocalFiles.resolveMimeType("application/octet-stream", "clip.mkv", "clip.mkv"),
        )
        assertEquals(
            "image/jpeg",
            AllowedLocalFiles.resolveMimeType(null, "Frames.jpg", "Frames.jpg"),
        )
        assertEquals(
            "application/zip",
            AllowedLocalFiles.resolveMimeType("*/*", "Still-in-motion_Source.zip", "source.zip"),
        )
    }

    @Test
    fun preservesExplicitSpecificMimeType() {
        assertEquals(
            "video/quicktime",
            AllowedLocalFiles.resolveMimeType("video/quicktime", "video.bin", "video.bin"),
        )
    }
}
