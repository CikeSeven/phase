package app.xiangyue.phase.workspace

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class GuestGroupSyncTest {
    private fun withTempRootfs(block: (File) -> Unit) {
        val rootfs = Files.createTempDirectory("phase-group-sync").toFile().canonicalFile
        try {
            block(rootfs)
        } finally {
            rootfs.deleteRecursively()
        }
    }

    @Test
    fun parsesProcStatusGroupsAndSkipsZeroAndInvalidTokens() {
        val status = """
            Name:	app.xiangyue.phase
            Uid:	10457	10457	10457	10457
            Gid:	10457	10457	10457	10457
            Groups:	0 1077 3003   9997	20457 50457 3003 -5 bad 4294967296
            VmPeak:	12345 kB
        """.trimIndent()
        assertEquals(
            listOf(1077L, 3003L, 9997L, 20457L, 50457L),
            GuestGroupSync.parseProcStatusGroups(status),
        )
        assertEquals(emptyList<Long>(), GuestGroupSync.parseProcStatusGroups("Name:\tfoo\nGroups:\t\n"))
        assertEquals(emptyList<Long>(), GuestGroupSync.parseProcStatusGroups("Name:\tfoo\nUid:\t0\n"))
    }

    @Test
    fun collectsRootChrootNetworkGidsWithoutDuplicates() {
        assertEquals(
            listOf(1077L, 3003L),
            GuestGroupSync.collectTargetGids(listOf(0L, 1077L, 3003L, 1077L), useRootChroot = false),
        )
        assertEquals(
            listOf(1077L, 3003L, 3004L),
            GuestGroupSync.collectTargetGids(listOf(1077L, 3003L), useRootChroot = true),
        )
        assertEquals(
            listOf(3003L, 3004L),
            GuestGroupSync.collectTargetGids(emptyList(), useRootChroot = true),
        )
    }

    @Test
    fun syncsMissingAndroidGroupsIntoEtcGroupAndGshadowIdempotently() = withTempRootfs { rootfs ->
        val etc = File(rootfs, "etc").apply { mkdirs() }
        val group = File(etc, "group").apply {
            writeText("root:x:0:\ndaemon:x:1:\nubuntu:x:1000:\n")
        }
        val gshadow = File(etc, "gshadow").apply {
            writeText("root:*::\ndaemon:*::\nubuntu:!::\n")
        }

        val added = GuestGroupSync.sync(rootfs, listOf(1077L, 3003L, 9997L, 20457L, 50457L))
        assertEquals(
            listOf(
                GuestGroupSync.GroupEntry("aid_external_storage", 1077L),
                GuestGroupSync.GroupEntry("aid_inet", 3003L),
                GuestGroupSync.GroupEntry("aid_everybody", 9997L),
                GuestGroupSync.GroupEntry("aid_20457", 20457L),
                GuestGroupSync.GroupEntry("aid_50457", 50457L),
            ),
            added,
        )
        assertEquals(
            """
                root:x:0:
                daemon:x:1:
                ubuntu:x:1000:
                aid_external_storage:x:1077:
                aid_inet:x:3003:
                aid_everybody:x:9997:
                aid_20457:x:20457:
                aid_50457:x:50457:
            """.trimIndent() + "\n",
            group.readText(),
        )
        assertEquals(
            """
                root:*::
                daemon:*::
                ubuntu:!::
                aid_external_storage:!::
                aid_inet:!::
                aid_everybody:!::
                aid_20457:!::
                aid_50457:!::
            """.trimIndent() + "\n",
            gshadow.readText(),
        )

        // Second sync must be a no-op.
        val beforeGroup = group.readText()
        val beforeGshadow = gshadow.readText()
        assertEquals(emptyList<GuestGroupSync.GroupEntry>(), GuestGroupSync.sync(rootfs, listOf(1077L, 3003L, 9997L, 20457L, 50457L)))
        assertEquals(beforeGroup, group.readText())
        assertEquals(beforeGshadow, gshadow.readText())
    }

    @Test
    fun preservesExistingGidsAndResolvesGroupNameCollisions() = withTempRootfs { rootfs ->
        val etc = File(rootfs, "etc").apply { mkdirs() }
        val group = File(etc, "group").apply {
            writeText(
                """
                root:x:0:
                custom_inet:x:3003:
                aid_everybody:x:8888:
                aid_9997:x:8889:
                """.trimIndent() + "\n",
            )
        }
        val gshadow = File(etc, "gshadow").apply {
            writeText("root:*::\naid_net_raw:!::\n")
        }

        val added = GuestGroupSync.sync(rootfs, listOf(0L, 3003L, 3004L, 9997L))
        assertEquals(
            listOf(
                GuestGroupSync.GroupEntry("aid_3004", 3004L),
                GuestGroupSync.GroupEntry("aid_gid_9997", 9997L),
            ),
            added,
        )
        assertTrue(group.readText().contains("custom_inet:x:3003:\n"))
        assertFalse(group.readText().contains("aid_inet:x:3003:"))
        assertTrue(group.readText().contains("aid_3004:x:3004:\n"))
        assertTrue(group.readText().contains("aid_gid_9997:x:9997:\n"))
        assertTrue(gshadow.readText().contains("aid_3004:!::\n"))
        assertTrue(gshadow.readText().contains("aid_gid_9997:!::\n"))
    }

    @Test
    fun handlesMissingTrailingNewlineAndAbsentGshadow() = withTempRootfs { rootfs ->
        val etc = File(rootfs, "etc").apply { mkdirs() }
        val group = File(etc, "group").apply {
            writeText("root:x:0:") // intentionally without trailing newline
        }

        val added = GuestGroupSync.sync(rootfs, listOf(3003L))
        assertEquals(listOf(GuestGroupSync.GroupEntry("aid_inet", 3003L)), added)
        assertEquals("root:x:0:\naid_inet:x:3003:\n", group.readText())
        assertFalse(File(etc, "gshadow").exists())
    }

    @Test
    fun temporarilyRelaxesReadOnlyGshadowModeAndRestoresOriginalMode() = withTempRootfs { rootfs ->
        val etc = File(rootfs, "etc").apply { mkdirs() }
        File(etc, "group").writeText("root:x:0:\n")
        val gshadow = File(etc, "gshadow").apply { writeText("root:*::\n") }

        var simulatedMode = 0x100 // 0400 (read-only owner)
        val modeTransitions = mutableListOf<Int>()
        val added = GuestGroupSync.sync(
            rootfs = rootfs,
            targetGids = listOf(3003L),
            readPosixMode = { file -> if (file == gshadow) simulatedMode else null },
            writePosixMode = { file, mode ->
                if (file == gshadow) {
                    simulatedMode = mode
                    modeTransitions.add(mode)
                }
            },
        )
        assertEquals(listOf(GuestGroupSync.GroupEntry("aid_inet", 3003L)), added)
        assertEquals(0x100, simulatedMode)
        assertTrue(modeTransitions.contains(0x180))
        assertEquals(0x100, modeTransitions.last())
        assertEquals("root:*::\naid_inet:!::\n", gshadow.readText())
    }

    @Test
    fun ignoresMissingEtcGroupAndNeverFollowsSymlinks() = withTempRootfs { rootfs ->
        // Missing /etc/group
        assertEquals(emptyList<GuestGroupSync.GroupEntry>(), GuestGroupSync.sync(rootfs, listOf(3003L)))
        assertFalse(File(rootfs, "etc/group").exists())

        // Symlinked /etc/group escaping outside rootfs
        val outside = Files.createTempFile("phase-outside-group", ".txt").toFile()
        try {
            outside.writeText("root:x:0:\n")
            val etc = File(rootfs, "etc").apply { mkdirs() }
            val groupLink = File(etc, "group")
            Files.createSymbolicLink(groupLink.toPath(), outside.toPath())

            assertEquals(emptyList<GuestGroupSync.GroupEntry>(), GuestGroupSync.sync(rootfs, listOf(3003L)))
            assertEquals("root:x:0:\n", outside.readText())

            // Real /etc/group but symlinked /etc/gshadow: group updates, symlinked gshadow untouched.
            groupLink.delete()
            File(etc, "group").writeText("root:x:0:\n")
            val gshadowLink = File(etc, "gshadow")
            Files.createSymbolicLink(gshadowLink.toPath(), outside.toPath())

            val added = GuestGroupSync.sync(rootfs, listOf(3003L))
            assertEquals(listOf(GuestGroupSync.GroupEntry("aid_inet", 3003L)), added)
            assertEquals("root:x:0:\naid_inet:x:3003:\n", File(etc, "group").readText())
            assertEquals("root:x:0:\n", outside.readText())
        } finally {
            outside.delete()
        }
    }
}
