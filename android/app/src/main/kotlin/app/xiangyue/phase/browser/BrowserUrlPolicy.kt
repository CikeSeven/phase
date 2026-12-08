package app.xiangyue.phase.browser

import java.net.URI
import java.net.URISyntaxException
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * 浏览器 URL 安全校验、脱敏展示与截图尺寸约束。
 *
 * 纯 JVM 实现，不依赖 Android Framework 类，便于在 JVM 单元测试直接覆盖所有边界。
 */
object BrowserUrlPolicy {
    const val MAX_URL_LENGTH = 4096
    const val MAX_HREF_LENGTH = 300
    const val DEFAULT_MAX_SCREENSHOT_SIDE = 1568
    private val SCHEME_PREFIX_REGEX = Regex("^([a-zA-Z][a-zA-Z0-9+.-]*):")

    sealed interface ValidationResult {
        data class Allowed(val normalizedUrl: String) : ValidationResult
        data class Rejected(val errorCode: String, val message: String) : ValidationResult
    }

    fun validateNavigationUrl(raw: String?): ValidationResult {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) {
            return ValidationResult.Rejected("invalidUrl", "网址不能为空")
        }
        if (trimmed.length > MAX_URL_LENGTH) {
            return ValidationResult.Rejected("invalidUrl", "网址长度超过上限")
        }
        if (trimmed.any { it == '\u0000' || it == '\r' || it == '\n' }) {
            return ValidationResult.Rejected("invalidUrl", "网址包含非法控制字符")
        }
        val schemePrefix = SCHEME_PREFIX_REGEX.find(trimmed)?.groupValues?.get(1)?.lowercase()
        if (schemePrefix != null && schemePrefix != "http" && schemePrefix != "https") {
            return ValidationResult.Rejected(
                "unsupportedUrlScheme",
                "仅允许访问 http 或 https 网页",
            )
        }
        val uri = try {
            URI(trimmed)
        } catch (_: URISyntaxException) {
            return ValidationResult.Rejected("invalidUrl", "网址格式无效")
        }
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") {
            return ValidationResult.Rejected(
                "unsupportedUrlScheme",
                "仅允许访问 http 或 https 网页",
            )
        }
        if (uri.rawUserInfo != null) {
            return ValidationResult.Rejected(
                "unsafeUrl",
                "不允许在网址中携带认证信息",
            )
        }
        val host = uri.host
        if (host.isNullOrBlank()) {
            return ValidationResult.Rejected("invalidUrl", "网址缺少有效主机名")
        }
        return ValidationResult.Allowed(trimmed)
    }

    /**
     * 去除 userinfo、查询串与片段，供日志与错误回执安全展示。
     */
    fun sanitizeUrlForDisplay(raw: String?): String {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) return ""
        return try {
            val uri = URI(trimmed)
            val scheme = uri.scheme?.lowercase()
            if (scheme != "http" && scheme != "https") {
                return ""
            }
            val host = uri.host ?: return ""
            val port = if (uri.port != -1) ":${uri.port}" else ""
            val path = uri.rawPath.orEmpty()
            "$scheme://$host$port$path"
        } catch (_: URISyntaxException) {
            ""
        }
    }

    /**
     * 快照中保留可继续导航的 http/https 链接（剥离 userinfo 并限制长度）。
     */
    fun sanitizeHrefForSnapshot(raw: String?): String? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        val uri = try {
            URI(trimmed)
        } catch (_: URISyntaxException) {
            return null
        }
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") return null
        val host = uri.host ?: return null
        val port = if (uri.port != -1) ":${uri.port}" else ""
        val path = uri.rawPath.orEmpty()
        val query = uri.rawQuery?.let { "?$it" }.orEmpty()
        val rebuilt = "$scheme://$host$port$path$query"
        return if (rebuilt.length <= MAX_HREF_LENGTH) {
            rebuilt
        } else {
            rebuilt.substring(0, MAX_HREF_LENGTH)
        }
    }

    /**
     * 按最长边上限等比计算截图目标像素尺寸。
     */
    fun computeScreenshotDimensions(
        viewportWidth: Int,
        viewportHeight: Int,
        maxSide: Int = DEFAULT_MAX_SCREENSHOT_SIDE,
    ): Pair<Int, Int> {
        val safeW = max(1, viewportWidth)
        val safeH = max(1, viewportHeight)
        val limit = max(1, maxSide)
        val longest = max(safeW, safeH)
        if (longest <= limit) return safeW to safeH
        val scale = limit.toDouble() / longest.toDouble()
        val outW = max(1, (safeW * scale).roundToInt())
        val outH = max(1, (safeH * scale).roundToInt())
        return outW to outH
    }

    /**
     * 清理 WebView 默认 User-Agent 中的 `; wv` 标记，保留真实 Chromium 内核版本。
     */
    fun normalizeMobileUserAgent(raw: String): String =
        raw.replace(Regex(";\\s*wv\\b", RegexOption.IGNORE_CASE), "")
            .replace(Regex("\\s{2,}"), " ")
            .trim()

    /**
     * 将移动版 Chromium User-Agent 转换为桌面版，保留原始 Chrome 版本号。
     */
    fun toDesktopUserAgent(raw: String): String {
        val cleaned = normalizeMobileUserAgent(raw)
        val chromeVersion = Regex("Chrome/([0-9.]+)").find(cleaned)?.groupValues?.get(1)
            ?: "131.0.0.0"
        return "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/$chromeVersion Safari/537.36"
    }
}
