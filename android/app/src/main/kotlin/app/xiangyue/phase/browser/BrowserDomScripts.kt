package app.xiangyue.phase.browser

import app.xiangyue.phase.bridge.browser.BrowserInteractiveElement
import app.xiangyue.phase.bridge.browser.BrowserSnapshot

/**
 * 浏览器 DOM 快照抽取脚本与纯 Kotlin JSON 解析器。
 *
 * 不依赖 Android `org.json`（JVM 单测下为 stub），保证解析逻辑可在 JVM 单元测试直接覆盖。
 */
object BrowserDomScripts {
    const val MIN_MAX_CHARS = 500
    const val MAX_MAX_CHARS = 32000
    const val MIN_MAX_ELEMENTS = 10
    const val MAX_MAX_ELEMENTS = 150

    sealed interface ParseResult {
        data class Success(val snapshot: BrowserSnapshot) : ParseResult
        data class Failure(val errorCode: String, val message: String) : ParseResult
    }

    /**
     * 生成一次性抽取可读正文与可见交互元素列表的 JS 表达式。
     *
     * 为每个可见交互元素写入 `data-phase-ref="e1"..`，供后续交互动作按引用定位；
     * 密码框的 `value` 始终清空，避免把输入凭据写入快照。
     */
    fun buildSnapshotScript(maxChars: Int, maxElements: Int): String {
        val safeChars = maxChars.coerceIn(MIN_MAX_CHARS, MAX_MAX_CHARS)
        val safeElements = maxElements.coerceIn(MIN_MAX_ELEMENTS, MAX_MAX_ELEMENTS)
        return """
            (function() {
              try {
                var maxChars = $safeChars;
                var maxElements = $safeElements;
                var prev = document.querySelectorAll('[data-phase-ref]');
                for (var p = 0; p < prev.length; p++) {
                  prev[p].removeAttribute('data-phase-ref');
                }
                function norm(s) {
                  if (!s) return '';
                  return String(s).replace(/\s+/g, ' ').trim();
                }
                function cleanText(raw) {
                  if (!raw) return '';
                  return String(raw)
                    .replace(/\r\n/g, '\n')
                    .replace(/[ \t]+\n/g, '\n')
                    .replace(/\n{3,}/g, '\n\n')
                    .trim();
                }
                var bodyText = document.body ? (document.body.innerText || document.body.textContent || '') : '';
                var iframes = document.getElementsByTagName('iframe');
                for (var f = 0; f < iframes.length; f++) {
                  try {
                    if (iframes[f].contentDocument && iframes[f].contentDocument.body) {
                      var frameText = iframes[f].contentDocument.body.innerText || '';
                      if (frameText) bodyText += '\n' + frameText;
                    }
                  } catch (_) {}
                }
                var cleaned = cleanText(bodyText);
                var textTruncated = cleaned.length > maxChars;
                var textOut = textTruncated ? cleaned.slice(0, maxChars) : cleaned;

                var selector = [
                  'a[href]',
                  'button',
                  'input',
                  'textarea',
                  'select',
                  'summary',
                  '[role="button"]',
                  '[role="link"]',
                  '[role="textbox"]',
                  '[role="searchbox"]',
                  '[role="checkbox"]',
                  '[role="radio"]',
                  '[role="switch"]',
                  '[role="tab"]',
                  '[role="menuitem"]',
                  '[contenteditable="true"]'
                ].join(',');

                var nodes = document.querySelectorAll(selector);
                var elements = [];
                var totalVisible = 0;

                function inferRole(el, tag, inputType) {
                  var explicit = norm(el.getAttribute('role'));
                  if (explicit) return explicit;
                  if (tag === 'a') return 'link';
                  if (tag === 'button' || tag === 'summary') return 'button';
                  if (tag === 'textarea') return 'textbox';
                  if (tag === 'select') return 'combobox';
                  if (tag === 'input') {
                    if (inputType === 'checkbox') return 'checkbox';
                    if (inputType === 'radio') return 'radio';
                    if (inputType === 'submit' || inputType === 'button' || inputType === 'reset') return 'button';
                    if (inputType === 'search') return 'searchbox';
                    return 'textbox';
                  }
                  if (el.getAttribute('contenteditable') === 'true') return 'textbox';
                  return tag;
                }

                function accessibleName(el, tag) {
                  var aria = norm(el.getAttribute('aria-label'));
                  if (aria) return aria;
                  if (el.id) {
                    var label = document.querySelector('label[for="' + el.id.replace(/"/g, '\\"') + '"]');
                    if (label) {
                      var lt = norm(label.innerText || label.textContent);
                      if (lt) return lt;
                    }
                  }
                  var placeholder = norm(el.getAttribute('placeholder'));
                  if (placeholder) return placeholder;
                  var title = norm(el.getAttribute('title'));
                  if (title) return title;
                  var alt = norm(el.getAttribute('alt'));
                  if (alt) return alt;
                  if (tag === 'input') {
                    var type = (el.getAttribute('type') || 'text').toLowerCase();
                    if (type === 'submit' || type === 'button' || type === 'reset') {
                      var btnVal = norm(el.value);
                      if (btnVal) return btnVal;
                    }
                  }
                  return norm(el.innerText || el.textContent);
                }

                for (var i = 0; i < nodes.length; i++) {
                  var el = nodes[i];
                  var tag = (el.tagName || '').toLowerCase();
                  var inputType = tag === 'input' ? (el.getAttribute('type') || 'text').toLowerCase() : null;
                  if (tag === 'input' && inputType === 'hidden') continue;
                  var style = window.getComputedStyle(el);
                  if (!style || style.display === 'none' || style.visibility === 'hidden') continue;
                  if (parseFloat(style.opacity || '1') <= 0) continue;
                  var rect = el.getBoundingClientRect();
                  if (!rect || rect.width <= 0 || rect.height <= 0) continue;

                  totalVisible++;
                  if (elements.length >= maxElements) continue;

                  var ref = 'e' + totalVisible;
                  el.setAttribute('data-phase-ref', ref);

                  var name = accessibleName(el, tag).slice(0, 120);
                  var val = null;
                  if (tag === 'input') {
                    if (inputType !== 'password' && inputType !== 'file') {
                      val = typeof el.value === 'string' && el.value.length > 0 ? el.value.slice(0, 120) : null;
                    }
                  } else if (tag === 'textarea') {
                    val = typeof el.value === 'string' && el.value.length > 0 ? el.value.slice(0, 120) : null;
                  } else if (tag === 'select') {
                    var opt = el.options && el.selectedIndex >= 0 ? el.options[el.selectedIndex] : null;
                    val = opt ? norm(opt.text || opt.value).slice(0, 120) : null;
                  }

                  var href = null;
                  if (tag === 'a' && el.href) {
                    href = String(el.href);
                  }

                  var disabled = Boolean(el.disabled || el.getAttribute('aria-disabled') === 'true');
                  elements.push({
                    ref: ref,
                    tag: tag,
                    role: inferRole(el, tag, inputType),
                    name: name,
                    value: val,
                    href: href,
                    inputType: inputType,
                    disabled: disabled
                  });
                }

                return {
                  url: String(window.location.href || ''),
                  title: norm(document.title || ''),
                  text: textOut,
                  textTruncated: textTruncated,
                  elements: elements,
                  elementsTruncated: totalVisible > elements.length,
                  totalElements: totalVisible,
                  scrollY: Math.round(window.scrollY || window.pageYOffset || 0),
                  scrollHeight: Math.round((document.documentElement && document.documentElement.scrollHeight) || (document.body && document.body.scrollHeight) || 0),
                  viewportWidth: Math.round(window.innerWidth || 0),
                  viewportHeight: Math.round(window.innerHeight || 0)
                };
              } catch (e) {
                return { __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    fun parseSnapshotJson(
        raw: String?,
        tabId: String,
        fallbackUrl: String,
        fallbackTitle: String,
        canGoBack: Boolean,
        canGoForward: Boolean,
    ): ParseResult {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty() || trimmed == "null") {
            return ParseResult.Failure("snapshotFailed", "页面未能返回有效快照")
        }
        val parsed = try {
            var value = JsonMiniParser(trimmed).parseValue()
            // 兼容被二次字符串化的 evaluateJavascript 输出。
            if (value is String) {
                value = JsonMiniParser(value).parseValue()
            }
            value
        } catch (_: IllegalArgumentException) {
            return ParseResult.Failure("snapshotFailed", "页面快照数据解析失败")
        }
        @Suppress("UNCHECKED_CAST")
        val obj = parsed as? Map<String, Any?>
            ?: return ParseResult.Failure("snapshotFailed", "页面快照结构异常")

        val jsError = obj["__error"] as? String
        if (!jsError.isNullOrBlank()) {
            return ParseResult.Failure("snapshotFailed", "页面快照脚本执行失败：$jsError")
        }

        val url = (obj["url"] as? String).takeUnless { it.isNullOrBlank() } ?: fallbackUrl
        val title = (obj["title"] as? String) ?: fallbackTitle
        val text = (obj["text"] as? String).orEmpty()
        val textTruncated = (obj["textTruncated"] as? Boolean) ?: false
        val rawElements = (obj["elements"] as? List<*>) ?: emptyList<Any?>()
        val elements = buildList {
            for (item in rawElements) {
                @Suppress("UNCHECKED_CAST")
                val map = item as? Map<String, Any?> ?: continue
                val ref = (map["ref"] as? String)?.trim().orEmpty()
                if (ref.isEmpty()) continue
                val tag = (map["tag"] as? String)?.trim().orEmpty().ifEmpty { "unknown" }
                val role = (map["role"] as? String)?.trim().orEmpty().ifEmpty { tag }
                val name = (map["name"] as? String).orEmpty()
                val value = (map["value"] as? String)?.takeIf { it.isNotEmpty() }
                val href = BrowserUrlPolicy.sanitizeHrefForSnapshot(map["href"] as? String)
                val inputType = (map["inputType"] as? String)?.takeIf { it.isNotEmpty() }
                val disabled = (map["disabled"] as? Boolean) ?: false
                add(
                    BrowserInteractiveElement(
                        ref = ref,
                        tag = tag,
                        role = role,
                        name = name,
                        value = value,
                        href = href,
                        inputType = inputType,
                        disabled = disabled,
                    ),
                )
            }
        }
        val totalElements = asLong(obj["totalElements"], elements.size.toLong())
            .coerceAtLeast(elements.size.toLong())
        val elementsTruncated =
            (obj["elementsTruncated"] as? Boolean) ?: (totalElements > elements.size)

        return ParseResult.Success(
            BrowserSnapshot(
                tabId = tabId,
                url = url,
                title = title,
                text = text,
                textTruncated = textTruncated,
                elements = elements,
                elementsTruncated = elementsTruncated,
                totalElements = totalElements,
                scrollY = asLong(obj["scrollY"], 0L).coerceAtLeast(0L),
                scrollHeight = asLong(obj["scrollHeight"], 0L).coerceAtLeast(0L),
                viewportWidth = asLong(obj["viewportWidth"], 0L).coerceAtLeast(0L),
                viewportHeight = asLong(obj["viewportHeight"], 0L).coerceAtLeast(0L),
                canGoBack = canGoBack,
                canGoForward = canGoForward,
            ),
        )
    }

    private fun asLong(value: Any?, fallback: Long): Long = when (value) {
        is Long -> value
        is Int -> value.toLong()
        is Double -> value.toLong()
        is Number -> value.toLong()
        else -> fallback
    }
}

/**
 * 极简 RFC 8259 JSON 递归下降解析器，供纯 JVM 单元测试与运行时共用。
 */
internal class JsonMiniParser(private val input: String) {
    private var pos = 0

    fun parseValue(): Any? {
        skipWhitespace()
        if (pos >= input.length) throw IllegalArgumentException("Unexpected end of JSON")
        val value = when (input[pos]) {
            '{' -> parseObject()
            '[' -> parseArray()
            '"' -> parseString()
            't' -> consumeLiteral("true", true)
            'f' -> consumeLiteral("false", false)
            'n' -> consumeLiteral("null", null)
            '-', in '0'..'9' -> parseNumber()
            else -> throw IllegalArgumentException("Unexpected character at $pos")
        }
        return value
    }

    private fun parseObject(): Map<String, Any?> {
        pos++ // '{'
        skipWhitespace()
        val result = LinkedHashMap<String, Any?>()
        if (peek() == '}') {
            pos++
            return result
        }
        while (true) {
            skipWhitespace()
            if (peek() != '"') throw IllegalArgumentException("Expected string key at $pos")
            val key = parseString()
            skipWhitespace()
            if (peek() != ':') throw IllegalArgumentException("Expected ':' at $pos")
            pos++
            val value = parseValue()
            result[key] = value
            skipWhitespace()
            when (peek()) {
                ',' -> pos++
                '}' -> {
                    pos++
                    return result
                }
                else -> throw IllegalArgumentException("Expected ',' or '}' at $pos")
            }
        }
    }

    private fun parseArray(): List<Any?> {
        pos++ // '['
        skipWhitespace()
        val result = ArrayList<Any?>()
        if (peek() == ']') {
            pos++
            return result
        }
        while (true) {
            result.add(parseValue())
            skipWhitespace()
            when (peek()) {
                ',' -> pos++
                ']' -> {
                    pos++
                    return result
                }
                else -> throw IllegalArgumentException("Expected ',' or ']' at $pos")
            }
        }
    }

    private fun parseString(): String {
        pos++ // opening '"'
        val sb = StringBuilder()
        while (pos < input.length) {
            val ch = input[pos++]
            when (ch) {
                '"' -> return sb.toString()
                '\\' -> {
                    if (pos >= input.length) throw IllegalArgumentException("Unterminated escape")
                    when (val esc = input[pos++]) {
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        '/' -> sb.append('/')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> {
                            if (pos + 4 > input.length) {
                                throw IllegalArgumentException("Invalid unicode escape")
                            }
                            val hex = input.substring(pos, pos + 4)
                            pos += 4
                            sb.append(hex.toInt(16).toChar())
                        }
                        else -> throw IllegalArgumentException("Invalid escape \\$esc")
                    }
                }
                else -> sb.append(ch)
            }
        }
        throw IllegalArgumentException("Unterminated string")
    }

    private fun parseNumber(): Number {
        val start = pos
        if (peek() == '-') pos++
        while (pos < input.length && input[pos] in '0'..'9') pos++
        var isFloat = false
        if (peek() == '.') {
            isFloat = true
            pos++
            while (pos < input.length && input[pos] in '0'..'9') pos++
        }
        if (peek() == 'e' || peek() == 'E') {
            isFloat = true
            pos++
            if (peek() == '+' || peek() == '-') pos++
            while (pos < input.length && input[pos] in '0'..'9') pos++
        }
        val token = input.substring(start, pos)
        return if (isFloat) {
            token.toDoubleOrNull() ?: throw IllegalArgumentException("Invalid double: $token")
        } else {
            token.toLongOrNull()
                ?: token.toDoubleOrNull()
                ?: throw IllegalArgumentException("Invalid number: $token")
        }
    }

    private fun consumeLiteral(literal: String, value: Any?): Any? {
        if (!input.startsWith(literal, pos)) {
            throw IllegalArgumentException("Expected $literal at $pos")
        }
        pos += literal.length
        return value
    }

    private fun skipWhitespace() {
        while (pos < input.length && input[pos].isWhitespace()) pos++
    }

    private fun peek(): Char? = if (pos < input.length) input[pos] else null
}
