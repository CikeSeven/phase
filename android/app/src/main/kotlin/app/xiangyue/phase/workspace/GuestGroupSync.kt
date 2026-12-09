package app.xiangyue.phase.workspace

import java.io.File
import java.io.FileOutputStream

/**
 * Synchronizes host Android supplementary group IDs into a guest Ubuntu rootfs's
 * `/etc/group` (and `/etc/gshadow` when present).
 *
 * Input: guest rootfs directory and positive supplementary GIDs carried by the process.
 * Output: the list of newly appended `(name, gid)` entries (empty when already synced).
 * Side effects: appends missing group entries to `<rootfs>/etc/group` and `<rootfs>/etc/gshadow`
 * in place without following symlinks or altering existing entries/ownership.
 */
object GuestGroupSync {
    const val AID_INET = 3003L
    const val AID_NET_RAW = 3004L
    private const val MAX_GID = 0xFFFF_FFFFL
    private const val OWNER_RW_MASK = 0x180 // 0600

    private val KNOWN_ANDROID_GROUPS: Map<Long, String> = mapOf(
        1000L to "aid_system",
        1001L to "aid_radio",
        1002L to "aid_bluetooth",
        1003L to "aid_graphics",
        1004L to "aid_input",
        1005L to "aid_audio",
        1006L to "aid_camera",
        1007L to "aid_log",
        1015L to "aid_sdcard_rw",
        1023L to "aid_media_rw",
        1028L to "aid_sdcard_r",
        1077L to "aid_external_storage",
        1078L to "aid_ext_data_rw",
        1079L to "aid_ext_obb_rw",
        2000L to "aid_shell",
        3001L to "aid_net_bt_admin",
        3002L to "aid_net_bt",
        AID_INET to "aid_inet",
        AID_NET_RAW to "aid_net_raw",
        3005L to "aid_net_admin",
        3006L to "aid_net_bw_stats",
        3007L to "aid_net_bw_acct",
        3009L to "aid_readproc",
        3010L to "aid_wakelock",
        9997L to "aid_everybody",
    )

    data class GroupEntry(
        val name: String,
        val gid: Long,
    )

    /** Parses the `Groups:` line from Linux/Android `/proc/self/status` content. */
    fun parseProcStatusGroups(statusText: String): List<Long> {
        val gids = LinkedHashSet<Long>()
        for (rawLine in statusText.lineSequence()) {
            if (!rawLine.startsWith("Groups:")) continue
            val payload = rawLine.substring("Groups:".length).trim()
            if (payload.isEmpty()) break
            for (token in payload.split(Regex("\\s+"))) {
                val gid = token.toLongOrNull() ?: continue
                if (gid in 1L..MAX_GID) {
                    gids.add(gid)
                }
            }
            break
        }
        return gids.toList()
    }

    /** Reads the current process's supplementary GIDs from `/proc/self/status`. */
    fun readProcessSupplementaryGids(statusFile: File = File("/proc/self/status")): List<Long> =
        runCatching { parseProcStatusGroups(statusFile.readText(Charsets.UTF_8)) }
            .getOrDefault(emptyList())

    /** Combines host supplementary GIDs with Root chroot's explicit network GIDs. */
    fun collectTargetGids(
        processGids: Collection<Long>,
        useRootChroot: Boolean,
    ): List<Long> {
        val merged = LinkedHashSet<Long>()
        for (gid in processGids) {
            if (gid in 1L..MAX_GID) merged.add(gid)
        }
        if (useRootChroot) {
            merged.add(AID_INET)
            merged.add(AID_NET_RAW)
        }
        return merged.toList()
    }

    /**
     * Ensures every positive GID in [targetGids] has an entry in `<rootfs>/etc/group`
     * (and mirrors added group names to `<rootfs>/etc/gshadow` when present).
     *
     * PRoot `-0` spoofs `getuid`/`getgid` as 0 but leaves `getgroups(2)` untouched, so
     * Ubuntu's interactive `/etc/bash.bashrc` (`$(groups)`) and `groups`/`id` report
     * `cannot find name for group ID <gid>` unless these host GIDs exist in `/etc/group`.
     */
    fun sync(
        rootfs: File,
        targetGids: Collection<Long>,
        readPosixMode: ((File) -> Int?)? = null,
        writePosixMode: ((File, Int) -> Unit)? = null,
    ): List<GroupEntry> {
        val validTargets = LinkedHashSet<Long>()
        for (gid in targetGids) {
            if (gid in 1L..MAX_GID) validTargets.add(gid)
        }
        if (validTargets.isEmpty()) return emptyList()

        val canonicalRoot = rootfs.canonicalFile
        val rootPrefix = canonicalRoot.path + File.separator
        val etcDir = File(canonicalRoot, "etc")
        if (!isContainedRealDirectory(etcDir, rootPrefix)) return emptyList()

        val etcPrefix = etcDir.path + File.separator
        val groupFile = File(etcDir, "group")
        if (!isContainedRegularFile(groupFile, etcPrefix)) return emptyList()

        val groupContent = groupFile.readText(Charsets.UTF_8)
        val existingNames = HashSet<String>()
        val existingGids = HashSet<Long>()
        parseGroupFile(groupContent, existingNames, existingGids)

        val missingGids = validTargets.filter { it !in existingGids }
        if (missingGids.isEmpty()) return emptyList()

        val gshadowFile = File(etcDir, "gshadow")
        val hasGshadow = isContainedRegularFile(gshadowFile, etcPrefix)
        val existingGshadowNames = HashSet<String>()
        var gshadowContent: String? = null
        if (hasGshadow) {
            gshadowContent = runCatching {
                withReadableWritableMode(gshadowFile, readPosixMode, writePosixMode) {
                    gshadowFile.readText(Charsets.UTF_8)
                }
            }.getOrNull()
            if (gshadowContent != null) {
                parseGshadowNames(gshadowContent, existingGshadowNames)
            }
        }

        val usedNames = HashSet<String>(existingNames.size + existingGshadowNames.size).apply {
            addAll(existingNames)
            addAll(existingGshadowNames)
        }
        val entriesToAdd = missingGids.map { gid ->
            val name = chooseUniqueGroupName(gid, usedNames)
            usedNames.add(name)
            GroupEntry(name = name, gid = gid)
        }

        val groupAppend = buildString {
            if (groupContent.isNotEmpty() && !groupContent.endsWith("\n")) {
                append('\n')
            }
            for (entry in entriesToAdd) {
                append(entry.name)
                append(":x:")
                append(entry.gid)
                append(":\n")
            }
        }
        FileOutputStream(groupFile, true).use { stream ->
            stream.write(groupAppend.toByteArray(Charsets.UTF_8))
        }

        if (hasGshadow) {
            runCatching {
                withReadableWritableMode(gshadowFile, readPosixMode, writePosixMode) {
                    val currentGshadow = gshadowContent ?: gshadowFile.readText(Charsets.UTF_8)
                    if (gshadowContent == null) {
                        parseGshadowNames(currentGshadow, existingGshadowNames)
                    }
                    val missingGshadow = entriesToAdd.filter { it.name !in existingGshadowNames }
                    if (missingGshadow.isNotEmpty()) {
                        val gshadowAppend = buildString {
                            if (currentGshadow.isNotEmpty() && !currentGshadow.endsWith("\n")) {
                                append('\n')
                            }
                            for (entry in missingGshadow) {
                                append(entry.name)
                                append(":!::\n")
                            }
                        }
                        FileOutputStream(gshadowFile, true).use { stream ->
                            stream.write(gshadowAppend.toByteArray(Charsets.UTF_8))
                        }
                    }
                }
            }
        }

        return entriesToAdd
    }

    private fun isContainedRealDirectory(dir: File, parentPrefix: String): Boolean {
        if (!dir.isDirectory) return false
        val canonical = runCatching { dir.canonicalPath }.getOrNull() ?: return false
        return canonical == dir.absolutePath && canonical.startsWith(parentPrefix)
    }

    private fun isContainedRegularFile(file: File, parentPrefix: String): Boolean {
        if (!file.isFile) return false
        val canonical = runCatching { file.canonicalPath }.getOrNull() ?: return false
        return canonical == file.absolutePath && canonical.startsWith(parentPrefix)
    }

    private fun parseGroupFile(
        content: String,
        namesOut: MutableSet<String>,
        gidsOut: MutableSet<Long>,
    ) {
        for (rawLine in content.lineSequence()) {
            val line = rawLine.trimEnd('\r')
            if (line.isEmpty() || line.startsWith("#")) continue
            val parts = line.split(':')
            if (parts.size < 3) continue
            val name = parts[0].trim()
            if (name.isNotEmpty()) namesOut.add(name)
            parts[2].trim().toLongOrNull()?.let { gidsOut.add(it) }
        }
    }

    private fun parseGshadowNames(content: String, namesOut: MutableSet<String>) {
        for (rawLine in content.lineSequence()) {
            val line = rawLine.trimEnd('\r')
            if (line.isEmpty() || line.startsWith("#")) continue
            val colon = line.indexOf(':')
            if (colon <= 0) continue
            val name = line.substring(0, colon).trim()
            if (name.isNotEmpty()) namesOut.add(name)
        }
    }

    private fun chooseUniqueGroupName(gid: Long, usedNames: Set<String>): String {
        val preferred = KNOWN_ANDROID_GROUPS[gid]
        if (preferred != null && preferred !in usedNames) {
            return preferred
        }
        val base = "aid_$gid"
        if (base !in usedNames) {
            return base
        }
        val fallback = "aid_gid_$gid"
        if (fallback !in usedNames) {
            return fallback
        }
        var suffix = 2
        while (true) {
            val candidate = "${fallback}_$suffix"
            if (candidate !in usedNames) return candidate
            suffix++
        }
    }

    private fun <T> withReadableWritableMode(
        file: File,
        readPosixMode: ((File) -> Int?)?,
        writePosixMode: ((File, Int) -> Unit)?,
        block: () -> T,
    ): T {
        val originalMode = if (readPosixMode != null && writePosixMode != null) {
            readPosixMode(file)
        } else {
            null
        }
        val needsTempChmod = originalMode != null && (originalMode and OWNER_RW_MASK) != OWNER_RW_MASK
        if (needsTempChmod && writePosixMode != null) {
            writePosixMode(file, originalMode or OWNER_RW_MASK)
        }
        return try {
            block()
        } finally {
            if (needsTempChmod && writePosixMode != null) {
                runCatching { writePosixMode(file, originalMode) }
            }
        }
    }
}
