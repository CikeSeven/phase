package app.xiangyue.phase.shizuku

import android.graphics.Rect
import android.os.Build
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Snapshot metadata and JSON codec shared between privileged main-screen driver and host.
 *
 * Node identity is matched strictly by bounds, viewId, className, text and description so
 * short-lived `UiAutomation` sessions preserve the same `targetChanged` safety guarantees as
 * `AccessibilityDriver`.
 */
internal data class CachedNodeSignature(
    val id: String,
    val bounds: List<Int>,
    val viewId: String?,
    val className: String?,
    val text: String?,
    val description: String?,
    val clickable: Boolean,
    val editable: Boolean,
    val scrollable: Boolean,
)

internal data class MainScreenSnapshotCache(
    val id: String,
    val packageName: String,
    val windowId: Int,
    val fingerprint: String,
    val nodes: Map<String, CachedNodeSignature>,
)

internal object MainScreenSnapshot {
    private const val MAX_VISITED = 500
    private const val MAX_NODES = 80
    private const val TEXT_BUDGET = 2400

    fun isManualSensitive(
        isPassword: Boolean,
        isEditable: Boolean,
        isClickable: Boolean,
        text: String?,
        hintText: String?,
        contentDescription: String?,
    ): Boolean {
        if (isPassword) return true
        val hint = "${hintText.orEmpty()} ${contentDescription.orEmpty()}".lowercase()
        if (isEditable && listOf("密码", "验证码", "password", "verification code").any(hint::contains)) {
            return true
        }
        return isClickable && text in setOf("确认支付", "立即支付", "付款", "支付")
    }

    fun isManualSensitive(node: AccessibilityNodeInfo): Boolean = isManualSensitive(
        isPassword = node.isPassword,
        isEditable = node.isEditable,
        isClickable = node.isClickable,
        text = node.text?.toString(),
        hintText = if (Build.VERSION.SDK_INT >= 26) node.hintText?.toString() else null,
        contentDescription = node.contentDescription?.toString(),
    )

    fun matches(
        expected: CachedNodeSignature,
        bounds: List<Int>,
        viewId: String?,
        className: String?,
        text: String?,
        description: String?,
    ): Boolean = expected.bounds == bounds &&
        expected.viewId == viewId &&
        expected.className == className &&
        expected.text == text &&
        expected.description == description

    fun capture(
        root: AccessibilityNodeInfo,
        target: String,
        rotation: Int,
        screenBoundsOverride: Rect? = null,
    ): Pair<Map<String, Any?>, MainScreenSnapshotCache> {
        val id = UUID.randomUUID().toString()
        val window = root.windowId
        val screen = screenBoundsOverride ?: Rect().also(root::getBoundsInScreen)
        val pending = ArrayDeque<Pair<AccessibilityNodeInfo, String?>>()
        pending.add(root to null)
        val output = mutableListOf<Map<String, Any?>>()
        val cachedNodes = mutableMapOf<String, CachedNodeSignature>()
        var visited = 0
        var textBudget = TEXT_BUDGET
        var truncated = false
        try {
            while (pending.isNotEmpty() && visited++ < MAX_VISITED && output.size < MAX_NODES) {
                val (node, parent) = pending.removeFirst()
                val shouldRecycle = node !== root
                try {
                    if (!node.isVisibleToUser) continue
                    if (isManualSensitive(node)) throw MainScreenBlocked("manualIntervention")
                    val bounds = Rect().also(node::getBoundsInScreen)
                    val originalText = readableText(node)
                    val originalDescription = node.contentDescription?.toString()
                    val meaningful = node.isClickable ||
                        node.isEditable ||
                        node.isScrollable ||
                        !originalText.isNullOrBlank() ||
                        !originalDescription.isNullOrBlank()
                    val nodeId = if (meaningful) "n${output.size}" else parent
                    val count = minOf(node.childCount, (MAX_VISITED - visited - pending.size).coerceAtLeast(0))
                    if (count < node.childCount) truncated = true
                    for (index in 0 until count) {
                        node.getChild(index)?.let { pending.add(it to nodeId) }
                    }
                    if (!meaningful) continue
                    fun clip(value: String?): String? {
                        if (value == null) return null
                        val clipped = value.take(minOf(100, textBudget))
                        textBudget -= clipped.length
                        if (clipped.length < value.length) truncated = true
                        return clipped
                    }
                    val boundsList = listOf(bounds.left, bounds.top, bounds.right, bounds.bottom)
                    val viewId = node.viewIdResourceName
                    val className = node.className?.toString()
                    cachedNodes[nodeId!!] = CachedNodeSignature(
                        id = nodeId,
                        bounds = boundsList,
                        viewId = viewId,
                        className = className,
                        text = originalText,
                        description = originalDescription,
                        clickable = node.isClickable,
                        editable = node.isEditable,
                        scrollable = node.isScrollable,
                    )
                    output.add(
                        mapOf(
                            "id" to nodeId,
                            "parentId" to parent,
                            "viewId" to viewId,
                            "className" to className,
                            "text" to clip(originalText),
                            "description" to clip(originalDescription),
                            "bounds" to boundsList,
                            "clickable" to node.isClickable,
                            "editable" to node.isEditable,
                            "scrollable" to node.isScrollable,
                            "enabled" to node.isEnabled,
                            "focused" to node.isFocused,
                            "checkable" to node.isCheckable,
                            "checked" to node.isChecked,
                            "selected" to node.isSelected,
                        ),
                    )
                } finally {
                    if (shouldRecycle) node.recycle()
                }
            }
            truncated = truncated || pending.isNotEmpty()
            val fingerprint = output.toString()
            val snapshot = mapOf(
                "id" to id,
                "capturedAt" to System.currentTimeMillis(),
                "packageName" to target,
                "windowId" to window,
                "screenBounds" to listOf(screen.left, screen.top, screen.right, screen.bottom),
                "rotation" to rotation,
                "truncated" to truncated,
                "nodes" to output,
            )
            val cache = MainScreenSnapshotCache(
                id = id,
                packageName = target,
                windowId = window,
                fingerprint = fingerprint,
                nodes = cachedNodes,
            )
            return snapshot to cache
        } finally {
            for ((node, _) in pending) {
                if (node !== root) node.recycle()
            }
        }
    }

    /** Finds a live visible enabled node matching [expected] strictly; caller owns recycling. */
    fun locateNode(root: AccessibilityNodeInfo, expected: CachedNodeSignature): AccessibilityNodeInfo? {
        val pending = ArrayDeque<AccessibilityNodeInfo>()
        pending.add(AccessibilityNodeInfo.obtain(root))
        var visited = 0
        try {
            while (pending.isNotEmpty() && visited++ < MAX_VISITED) {
                val node = pending.removeFirst()
                val bounds = Rect().also(node::getBoundsInScreen)
                val boundsList = listOf(bounds.left, bounds.top, bounds.right, bounds.bottom)
                if (node.isVisibleToUser &&
                    node.isEnabled &&
                    matches(
                        expected = expected,
                        bounds = boundsList,
                        viewId = node.viewIdResourceName,
                        className = node.className?.toString(),
                        text = readableText(node),
                        description = node.contentDescription?.toString(),
                    )
                ) {
                    return node
                }
                val count = minOf(node.childCount, (MAX_VISITED - visited - pending.size).coerceAtLeast(0))
                for (index in 0 until count) {
                    node.getChild(index)?.let { pending.add(it) }
                }
                node.recycle()
            }
            return null
        } finally {
            while (pending.isNotEmpty()) pending.removeFirst().recycle()
        }
    }

    fun readableText(node: AccessibilityNodeInfo): String? {
        if (Build.VERSION.SDK_INT >= 26 && node.isShowingHintText) return null
        return node.text?.toString()
    }
}

internal class MainScreenBlocked(val reason: String) : Exception(reason)

internal object JsonBundleCodec {
    fun encodeMap(map: Map<String, Any?>): String = toJsonObject(map).toString()

    fun decodeMap(json: String): Map<String, Any?> = fromJsonObject(JSONObject(json))

    private fun toJsonObject(map: Map<*, *>): JSONObject {
        val obj = JSONObject()
        for ((key, value) in map) {
            if (key is String) {
                obj.put(key, wrap(value))
            }
        }
        return obj
    }

    private fun toJsonArray(list: Iterable<*>): JSONArray {
        val array = JSONArray()
        for (item in list) {
            array.put(wrap(item))
        }
        return array
    }

    private fun wrap(value: Any?): Any = when (value) {
        null -> JSONObject.NULL
        is Map<*, *> -> toJsonObject(value)
        is Iterable<*> -> toJsonArray(value)
        is Boolean, is Int, is Long, is Double, is Float, is String -> value
        is Number -> value.toDouble()
        else -> value.toString()
    }

    private fun fromJsonObject(obj: JSONObject): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            map[key] = unwrap(obj.get(key))
        }
        return map
    }

    private fun fromJsonArray(array: JSONArray): List<Any?> = buildList(array.length()) {
        for (index in 0 until array.length()) {
            add(unwrap(array.get(index)))
        }
    }

    private fun unwrap(value: Any?): Any? = when (value) {
        null, JSONObject.NULL -> null
        is JSONObject -> fromJsonObject(value)
        is JSONArray -> fromJsonArray(value)
        else -> value
    }
}
