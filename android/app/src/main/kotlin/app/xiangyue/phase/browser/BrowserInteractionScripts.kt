package app.xiangyue.phase.browser

import app.xiangyue.phase.bridge.browser.BrowserActionAnchor
import app.xiangyue.phase.bridge.browser.BrowserScrollDirection

/**
 * 浏览器交互动作（click / type / select / scroll / wait / desktop-viewport）的 JS 生成与纯 Kotlin 解析器。
 *
 * 参考 ViaX 的受控输入框赋值（原型链 value setter + input/change 冒泡）、桌面视口注入与 80% 视口步进滚动；
 * 不依赖 Android `org.json`，保证全部脚本解析路径可在 JVM 单测直接验证。
 */
object BrowserInteractionScripts {

    sealed interface ActionParseResult {
        data class Success(
            val cx: Double? = null,
            val cy: Double? = null,
            val vw: Double? = null,
            val vh: Double? = null,
            val anchor: BrowserActionAnchor? = null,
            val selectedValue: String? = null,
            val selectedLabel: String? = null,
            val scrollY: Long? = null,
            val scrollHeight: Long? = null,
            val viewportHeight: Long? = null,
            val movedPx: Long? = null,
            val atTop: Boolean? = null,
            val atBottom: Boolean? = null,
            val matched: Boolean = false,
            val matchedCondition: String? = null,
            val evalValue: String? = null,
            val evalValueType: String? = null,
            val evalTruncated: Boolean? = null,
            val uploadedFileName: String? = null,
            val uploadedBytes: Long? = null,
        ) : ActionParseResult

        data class Failure(val errorCode: String, val message: String) : ActionParseResult
    }

    /** 将任意字符串编码为安全的 JavaScript 字符串字面量（带双引号）。 */
    fun jsStringLiteral(raw: String): String {
        val sb = StringBuilder(raw.length + 2)
        sb.append('"')
        for (ch in raw) {
            when (ch) {
                '\\' -> sb.append("\\\\")
                '"' -> sb.append("\\\"")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\u2028' -> sb.append("\\u2028")
                '\u2029' -> sb.append("\\u2029")
                else -> {
                    if (ch.code < 0x20) {
                        sb.append("\\u%04x".format(ch.code))
                    } else {
                        sb.append(ch)
                    }
                }
            }
        }
        sb.append('"')
        return sb.toString()
    }

    private const val HELPER_JS = """
        function norm(s) {
          if (!s) return '';
          return String(s).replace(/\s+/g, ' ').trim();
        }
        function clamp01(v) {
          if (typeof v !== 'number' || !isFinite(v)) return 0;
          return v < 0 ? 0 : (v > 1 ? 1 : v);
        }
        function labelOf(el) {
          if (!el) return '';
          var aria = norm(el.getAttribute && el.getAttribute('aria-label'));
          if (aria) return aria.slice(0, 80);
          var ph = norm(el.getAttribute && el.getAttribute('placeholder'));
          if (ph) return ph.slice(0, 80);
          var title = norm(el.getAttribute && el.getAttribute('title'));
          if (title) return title.slice(0, 80);
          var txt = norm(el.innerText || el.textContent);
          if (txt) return txt.slice(0, 80);
          if (typeof el.value === 'string' && el.type !== 'password') {
            return norm(el.value).slice(0, 80);
          }
          return '';
        }
        function anchorOf(el) {
          var vw = Math.max(1, window.innerWidth || 1);
          var vh = Math.max(1, window.innerHeight || 1);
          var r = el.getBoundingClientRect();
          var cx = r.left + r.width / 2;
          var cy = r.top + r.height / 2;
          return {
            cx: cx,
            cy: cy,
            vw: vw,
            vh: vh,
            normX: clamp01(cx / vw),
            normY: clamp01(cy / vh),
            normRectX: clamp01(r.left / vw),
            normRectY: clamp01(r.top / vh),
            normRectW: clamp01(r.width / vw),
            normRectH: clamp01(r.height / vh),
            targetName: labelOf(el)
          };
        }
    """

    /** 定位目标元素、滚入视口并返回精确视口坐标与归一化锚点，供原生 MotionEvent 派发。 */
    fun buildLocateForClickScript(ref: String): String {
        val refLit = jsStringLiteral(ref)
        return """
            (function() {
              try {
                $HELPER_JS
                var el = document.querySelector('[data-phase-ref=' + $refLit + ']');
                if (!el || !el.isConnected) {
                  return { __errorCode: 'elementNotFound', __error: '未找到引用元素 ' + $refLit + '，请重新 snapshot 获取最新引用' };
                }
                if (el.disabled || el.getAttribute('aria-disabled') === 'true') {
                  return { __errorCode: 'elementDisabled', __error: '目标元素当前不可点击（已禁用）' };
                }
                if (typeof el.scrollIntoView === 'function') {
                  el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
                }
                var r = el.getBoundingClientRect();
                if (!r || r.width <= 0 || r.height <= 0) {
                  return { __errorCode: 'elementNotVisible', __error: '目标元素当前不可见或尺寸为零' };
                }
                var a = anchorOf(el);
                a.ok = true;
                return a;
              } catch (e) {
                return { __errorCode: 'clickFailed', __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    /** 坐标点击定位：读取该点命中的元素名称并返回归一化坐标。 */
    fun buildLocatePointScript(x: Double, y: Double): String {
        return """
            (function() {
              try {
                $HELPER_JS
                var vw = Math.max(1, window.innerWidth || 1);
                var vh = Math.max(1, window.innerHeight || 1);
                var cx = Math.max(0, Math.min(vw, $x));
                var cy = Math.max(0, Math.min(vh, $y));
                var el = document.elementFromPoint(cx, cy);
                return {
                  ok: true,
                  cx: cx,
                  cy: cy,
                  vw: vw,
                  vh: vh,
                  normX: clamp01(cx / vw),
                  normY: clamp01(cy / vh),
                  targetName: labelOf(el)
                };
              } catch (e) {
                return { __errorCode: 'clickFailed', __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    /** 离屏 WebView 或 DOM 兜底点击（完整 pointer + mouse + click 事件链）。 */
    fun buildDomClickScript(ref: String?, x: Double?, y: Double?): String {
        val refExpr = if (ref != null) jsStringLiteral(ref) else "null"
        val xExpr = x?.toString() ?: "null"
        val yExpr = y?.toString() ?: "null"
        return """
            (function() {
              try {
                $HELPER_JS
                var ref = $refExpr;
                var el = null;
                var cx = $xExpr;
                var cy = $yExpr;
                if (ref !== null) {
                  el = document.querySelector('[data-phase-ref=' + ref + ']');
                  if (!el || !el.isConnected) {
                    return { __errorCode: 'elementNotFound', __error: '未找到引用元素 ' + ref + '，请重新 snapshot 获取最新引用' };
                  }
                  if (el.disabled || el.getAttribute('aria-disabled') === 'true') {
                    return { __errorCode: 'elementDisabled', __error: '目标元素当前不可点击（已禁用）' };
                  }
                  if (typeof el.scrollIntoView === 'function') {
                    el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
                  }
                } else if (cx !== null && cy !== null) {
                  el = document.elementFromPoint(cx, cy);
                }
                if (!el) {
                  return { __errorCode: 'elementNotFound', __error: '目标位置未命中可交互元素' };
                }
                var a = anchorOf(el);
                if (cx === null || cy === null) { cx = a.cx; cy = a.cy; }
                var evInit = { bubbles: true, cancelable: true, view: window, clientX: cx, clientY: cy };
                if (typeof el.focus === 'function') {
                  try { el.focus({ preventScroll: true }); } catch (_) {}
                }
                try {
                  if (typeof PointerEvent !== 'undefined') {
                    el.dispatchEvent(new PointerEvent('pointerdown', evInit));
                  }
                  el.dispatchEvent(new MouseEvent('mousedown', evInit));
                  if (typeof PointerEvent !== 'undefined') {
                    el.dispatchEvent(new PointerEvent('pointerup', evInit));
                  }
                  el.dispatchEvent(new MouseEvent('mouseup', evInit));
                } catch (_) {}
                if (typeof el.click === 'function') {
                  el.click();
                } else {
                  el.dispatchEvent(new MouseEvent('click', evInit));
                }
                a.ok = true;
                return a;
              } catch (e) {
                return { __errorCode: 'clickFailed', __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    /**
     * 向输入框键入文本（参考 ViaX `fill.js`：通过原型链 value setter + input/change 冒泡兼容 React/Vue）。
     *
     * 密码输入框标记 `isPassword: true`，不在返回值中回显任何明文内容。
     */
    fun buildTypeScript(
        ref: String,
        text: String,
        clear: Boolean,
        submit: Boolean,
    ): String {
        val refLit = jsStringLiteral(ref)
        val textLit = jsStringLiteral(text)
        return """
            (function() {
              try {
                $HELPER_JS
                var el = document.querySelector('[data-phase-ref=' + $refLit + ']');
                if (!el || !el.isConnected) {
                  return { __errorCode: 'elementNotFound', __error: '未找到输入框引用 ' + $refLit + '，请重新 snapshot 获取最新引用' };
                }
                if (el.disabled || el.readOnly || el.getAttribute('aria-disabled') === 'true') {
                  return { __errorCode: 'elementDisabled', __error: '目标输入框当前为禁用或只读状态' };
                }
                var tag = (el.tagName || '').toLowerCase();
                var inputType = tag === 'input' ? (el.getAttribute('type') || 'text').toLowerCase() : '';
                var editable = tag === 'textarea' ||
                  el.isContentEditable ||
                  el.getAttribute('contenteditable') === 'true' ||
                  (tag === 'input' && ['button','submit','reset','checkbox','radio','file','hidden','image'].indexOf(inputType) === -1);
                if (!editable) {
                  return { __errorCode: 'notEditable', __error: '目标元素不是可输入控件' };
                }
                if (typeof el.scrollIntoView === 'function') {
                  el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
                }
                el.focus();
                var valueToSet = $textLit;
                var shouldClear = $clear;
                if (tag === 'input' || tag === 'textarea') {
                  var nextVal = shouldClear ? valueToSet : (String(el.value || '') + valueToSet);
                  var proto = Object.getPrototypeOf(el);
                  var desc = proto && Object.getOwnPropertyDescriptor(proto, 'value');
                  var setter = desc && desc.set;
                  if (setter) {
                    setter.call(el, nextVal);
                  } else {
                    el.value = nextVal;
                  }
                  el.dispatchEvent(new Event('input', { bubbles: true }));
                  el.dispatchEvent(new Event('change', { bubbles: true }));
                } else {
                  var nextText = shouldClear ? valueToSet : (String(el.innerText || el.textContent || '') + valueToSet);
                  el.textContent = nextText;
                  el.dispatchEvent(new Event('input', { bubbles: true }));
                  el.dispatchEvent(new Event('change', { bubbles: true }));
                }
                if ($submit) {
                  var keyInit = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true };
                  el.dispatchEvent(new KeyboardEvent('keydown', keyInit));
                  el.dispatchEvent(new KeyboardEvent('keypress', keyInit));
                  el.dispatchEvent(new KeyboardEvent('keyup', keyInit));
                  var form = el.form || (el.closest && el.closest('form'));
                  if (form) {
                    if (typeof form.requestSubmit === 'function') {
                      form.requestSubmit();
                    } else if (typeof form.submit === 'function') {
                      form.submit();
                    }
                  }
                }
                var a = anchorOf(el);
                a.ok = true;
                a.isPassword = (tag === 'input' && inputType === 'password');
                return a;
              } catch (e) {
                return { __errorCode: 'typeFailed', __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    /** 选择 `<select>` 下拉框的目标选项（按 value 或可见文本 label 匹配）。 */
    fun buildSelectScript(ref: String, value: String?, label: String?): String {
        val refLit = jsStringLiteral(ref)
        val valLit = if (value != null) jsStringLiteral(value) else "null"
        val lblLit = if (label != null) jsStringLiteral(label) else "null"
        return """
            (function() {
              try {
                $HELPER_JS
                var el = document.querySelector('[data-phase-ref=' + $refLit + ']');
                if (!el || !el.isConnected) {
                  return { __errorCode: 'elementNotFound', __error: '未找到下拉框引用 ' + $refLit + '，请重新 snapshot 获取最新引用' };
                }
                if ((el.tagName || '').toLowerCase() !== 'select') {
                  return { __errorCode: 'notSelect', __error: '目标元素不是下拉选择框（select）' };
                }
                if (el.disabled || el.getAttribute('aria-disabled') === 'true') {
                  return { __errorCode: 'elementDisabled', __error: '目标下拉框当前已禁用' };
                }
                var wantVal = $valLit;
                var wantLabel = $lblLit;
                var options = el.options || [];
                var matchedIdx = -1;
                for (var i = 0; i < options.length; i++) {
                  var opt = options[i];
                  if (opt.disabled) continue;
                  var optVal = String(opt.value || '');
                  var optText = norm(opt.text || opt.label || '');
                  if (wantVal !== null && optVal === wantVal) { matchedIdx = i; break; }
                  if (wantLabel !== null && optText === norm(wantLabel)) { matchedIdx = i; break; }
                }
                if (matchedIdx < 0 && wantLabel !== null) {
                  var lowerWant = norm(wantLabel).toLowerCase();
                  for (var j = 0; j < options.length; j++) {
                    var o2 = options[j];
                    if (o2.disabled) continue;
                    if (norm(o2.text || o2.label || '').toLowerCase() === lowerWant) {
                      matchedIdx = j;
                      break;
                    }
                  }
                }
                if (matchedIdx < 0) {
                  return { __errorCode: 'optionNotFound', __error: '未在下拉框中找到匹配的选项' };
                }
                if (typeof el.scrollIntoView === 'function') {
                  el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
                }
                el.selectedIndex = matchedIdx;
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
                var chosen = options[matchedIdx];
                var a = anchorOf(el);
                a.ok = true;
                a.selectedValue = String(chosen.value || '');
                a.selectedLabel = norm(chosen.text || chosen.label || '');
                return a;
              } catch (e) {
                return { __errorCode: 'selectFailed', __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    /**
     * 滚动整页或指定容器（参考 ViaX `NativePageScroller` 默认 80% 视口步进）。
     */
    fun buildScrollScript(
        direction: BrowserScrollDirection,
        deltaY: Int?,
        ref: String?,
    ): String {
        val dirLit = jsStringLiteral(direction.name.lowercase())
        val deltaExpr = deltaY?.toString() ?: "null"
        val refExpr = if (ref != null) jsStringLiteral(ref) else "null"
        return """
            (function() {
              try {
                $HELPER_JS
                var dir = $dirLit;
                var explicitDelta = $deltaExpr;
                var ref = $refExpr;
                var container = null;
                if (ref !== null) {
                  container = document.querySelector('[data-phase-ref=' + ref + ']');
                  if (!container || !container.isConnected) {
                    return { __errorCode: 'elementNotFound', __error: '未找到待滚动容器引用 ' + ref };
                  }
                }
                var isDoc = container === null;
                var docEl = document.scrollingElement || document.documentElement || document.body;
                var viewH = isDoc ? Math.max(1, window.innerHeight || 1) : Math.max(1, container.clientHeight || 1);
                var scrollH = isDoc ? Math.max(viewH, (docEl && docEl.scrollHeight) || viewH) : Math.max(viewH, container.scrollHeight || viewH);
                var beforeTop = isDoc ? (window.scrollY || window.pageYOffset || 0) : (container.scrollTop || 0);
                var step = Math.round(viewH * 0.8);
                var targetTop = beforeTop;
                if (explicitDelta !== null) {
                  targetTop = beforeTop + explicitDelta;
                } else if (dir === 'up') {
                  targetTop = beforeTop - step;
                } else if (dir === 'top') {
                  targetTop = 0;
                } else if (dir === 'bottom') {
                  targetTop = Math.max(0, scrollH - viewH);
                } else {
                  targetTop = beforeTop + step;
                }
                targetTop = Math.max(0, Math.min(Math.max(0, scrollH - viewH), targetTop));
                if (isDoc) {
                  window.scrollTo({ top: targetTop, left: window.scrollX || 0, behavior: 'instant' });
                } else {
                  container.scrollTop = targetTop;
                }
                var afterTop = isDoc ? (window.scrollY || window.pageYOffset || 0) : (container.scrollTop || 0);
                var movedPx = Math.round(afterTop - beforeTop);
                var movingDown = (explicitDelta !== null ? explicitDelta >= 0 : (dir === 'down' || dir === 'bottom'));
                return {
                  ok: true,
                  scrollY: Math.round(afterTop),
                  scrollHeight: Math.round(scrollH),
                  viewportHeight: Math.round(viewH),
                  movedPx: movedPx,
                  atTop: afterTop <= 1,
                  atBottom: (afterTop + viewH) >= (scrollH - 2),
                  normX: 0.84,
                  normY: movingDown ? 0.72 : 0.28,
                  normEndX: 0.84,
                  normEndY: movingDown ? 0.26 : 0.74,
                  targetName: isDoc ? '' : labelOf(container)
                };
              } catch (e) {
                return { __errorCode: 'scrollFailed', __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    /** 探测页面是否已出现目标文本或可见 CSS 选择器（用于 wait 轮询）。 */
    fun buildWaitProbeScript(text: String?, selector: String?): String {
        val textLit = if (text != null) jsStringLiteral(text) else "null"
        val selLit = if (selector != null) jsStringLiteral(selector) else "null"
        return """
            (function() {
              try {
                var wantText = $textLit;
                var wantSel = $selLit;
                if (wantSel !== null) {
                  var node;
                  try {
                    node = document.querySelector(wantSel);
                  } catch (selErr) {
                    return { __errorCode: 'invalidSelector', __error: '无效的 CSS 选择器：' + String(selErr && selErr.message ? selErr.message : selErr) };
                  }
                  if (node && node.isConnected) {
                    var st = window.getComputedStyle(node);
                    var r = node.getBoundingClientRect();
                    if (st && st.display !== 'none' && st.visibility !== 'hidden' && r && r.width > 0 && r.height > 0) {
                      return { ok: true, matched: true, matchedCondition: 'selector' };
                    }
                  }
                  return { ok: true, matched: false };
                }
                if (wantText !== null) {
                  var body = document.body ? (document.body.innerText || document.body.textContent || '') : '';
                  var frames = document.getElementsByTagName('iframe');
                  for (var i = 0; i < frames.length; i++) {
                    try {
                      if (frames[i].contentDocument && frames[i].contentDocument.body) {
                        body += '\n' + (frames[i].contentDocument.body.innerText || '');
                      }
                    } catch (_) {}
                  }
                  if (body.indexOf(wantText) !== -1) {
                    return { ok: true, matched: true, matchedCondition: 'text' };
                  }
                  return { ok: true, matched: false };
                }
                return { ok: true, matched: true, matchedCondition: 'ms' };
              } catch (e) {
                return { __errorCode: 'waitFailed', __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    /**
     * 在当前页面受限执行同步 JavaScript 表达式或语句块，安全序列化返回值并按 `maxChars` 截断。
     */
    fun buildEvalScript(script: String, maxChars: Int = 4000): String {
        val boundedMax = maxChars.coerceIn(200, 16_000)
        val scriptLit = jsStringLiteral(script)
        return """
            (function() {
              try {
                var code = $scriptLit;
                var fn;
                try {
                  fn = new Function('return (\n' + code + '\n)');
                } catch (_) {
                  fn = new Function(code);
                }
                var val = fn();
                if (val && typeof val.then === 'function') {
                  return { __errorCode: 'evalFailed', __error: 'eval 仅支持同步表达式或同步函数体，不支持直接返回 Promise' };
                }
                var valueType = val === null ? 'null' : (Array.isArray(val) ? 'array' : typeof val);
                var serialized;
                if (val === undefined) {
                  serialized = 'undefined';
                } else if (typeof val === 'string') {
                  serialized = val;
                } else if (typeof val === 'number' || typeof val === 'boolean' || val === null) {
                  serialized = String(val);
                } else {
                  var seen = [];
                  try {
                    serialized = JSON.stringify(val, function(k, v) {
                      if (typeof v === 'object' && v !== null) {
                        if (typeof Node !== 'undefined' && v instanceof Node) {
                          return '<' + (v.nodeName || 'Node').toLowerCase() + '>';
                        }
                        if (seen.indexOf(v) !== -1) return '[Circular]';
                        seen.push(v);
                      }
                      if (typeof v === 'bigint') return v.toString();
                      return v;
                    }, 2);
                  } catch (_) {
                    serialized = String(val);
                  }
                }
                if (typeof serialized !== 'string') serialized = String(serialized);
                var limit = $boundedMax;
                var truncated = serialized.length > limit;
                if (truncated) {
                  serialized = serialized.slice(0, limit);
                }
                return {
                  ok: true,
                  evalValue: serialized,
                  evalValueType: valueType,
                  evalTruncated: truncated
                };
              } catch (e) {
                return { __errorCode: 'evalFailed', __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    /**
     * 通过 `DataTransfer` + `File` 构造器向 `<input type="file">` 注入本地文件并派发 `input`/`change` 冒泡事件。
     */
    fun buildUploadScript(
        ref: String,
        fileName: String,
        mimeType: String,
        base64Content: String,
    ): String {
        val refLit = jsStringLiteral(ref)
        val nameLit = jsStringLiteral(fileName)
        val mimeLit = jsStringLiteral(mimeType)
        val b64Lit = jsStringLiteral(base64Content)
        return """
            (function() {
              try {
                $HELPER_JS
                var el = document.querySelector('[data-phase-ref=' + $refLit + ']');
                if (!el || !el.isConnected) {
                  return { __errorCode: 'elementNotFound', __error: '未找到文件上传控件引用 ' + $refLit + '，请重新 snapshot 获取最新引用' };
                }
                var tag = (el.tagName || '').toLowerCase();
                var inputType = tag === 'input' ? (el.getAttribute('type') || '').toLowerCase() : '';
                if (tag !== 'input' || inputType !== 'file') {
                  return { __errorCode: 'notFileInput', __error: '目标元素不是文件选择框（input[type=file]）' };
                }
                if (el.disabled || el.getAttribute('aria-disabled') === 'true') {
                  return { __errorCode: 'elementDisabled', __error: '目标文件上传控件当前已禁用' };
                }
                if (typeof DataTransfer === 'undefined' || typeof File === 'undefined') {
                  return { __errorCode: 'uploadFailed', __error: '当前页面运行环境不支持编程式文件注入' };
                }
                var binary = atob($b64Lit);
                var len = binary.length;
                var bytes = new Uint8Array(len);
                for (var i = 0; i < len; i++) {
                  bytes[i] = binary.charCodeAt(i);
                }
                var file = new File([bytes], $nameLit, { type: $mimeLit });
                var dt = new DataTransfer();
                dt.items.add(file);
                if (typeof el.scrollIntoView === 'function') {
                  el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
                }
                el.files = dt.files;
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
                var a = anchorOf(el);
                a.ok = true;
                a.uploadedFileName = $nameLit;
                a.uploadedBytes = len;
                return a;
              } catch (e) {
                return { __errorCode: 'uploadFailed', __error: String(e && e.message ? e.message : e) };
              }
            })();
        """.trimIndent()
    }

    /**
     * 参考 ViaX `assets/web/head/desktop-viewport.js`：桌面模式下重写 viewport meta 为宽屏视口，
     * 避免移动端自适应站点仅凭 Desktop UA 仍按窄屏排版。
     */
    fun buildDesktopViewportScript(widthPx: Int = 1280): String = """
        (function() {
          try {
            var head = document.getElementsByTagName('head')[0];
            if (!head) return;
            var meta = document.createElement('meta');
            meta.setAttribute('name', 'viewport');
            document.querySelectorAll('meta[name="viewport"]').forEach(function(el) {
              if (el.hasAttribute('data-phase-width')) {
                meta = el;
              } else {
                el.remove();
              }
            });
            var w = window.innerWidth || $widthPx;
            if (meta.hasAttribute('data-phase-width')) {
              w = parseInt(meta.getAttribute('data-phase-width'), 10) || w;
            }
            meta.setAttribute('content', 'width=' + Math.max($widthPx, w) + ', user-scalable=1');
            meta.setAttribute('data-phase-width', String(w));
            if (!meta.parentNode) head.appendChild(meta);
          } catch (_) {}
        })();
    """.trimIndent()

    fun parseActionJson(raw: String?, fallbackErrorCode: String): ActionParseResult {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty() || trimmed == "null") {
            return ActionParseResult.Failure(fallbackErrorCode, "网页未能返回操作结果")
        }
        val parsed = try {
            var value = JsonMiniParser(trimmed).parseValue()
            if (value is String) {
                value = JsonMiniParser(value).parseValue()
            }
            value
        } catch (_: IllegalArgumentException) {
            return ActionParseResult.Failure(fallbackErrorCode, "网页操作结果解析失败")
        }
        @Suppress("UNCHECKED_CAST")
        val obj = parsed as? Map<String, Any?>
            ?: return ActionParseResult.Failure(fallbackErrorCode, "网页操作结果格式异常")

        val errMsg = obj["__error"] as? String
        if (!errMsg.isNullOrBlank()) {
            val errCode = (obj["__errorCode"] as? String)?.takeIf { it.isNotBlank() } ?: fallbackErrorCode
            return ActionParseResult.Failure(errCode, errMsg)
        }

        val normX = asDouble(obj["normX"])
        val normY = asDouble(obj["normY"])
        val normRectX = asDouble(obj["normRectX"])
        val normRectY = asDouble(obj["normRectY"])
        val normRectW = asDouble(obj["normRectW"])
        val normRectH = asDouble(obj["normRectH"])
        val normEndX = asDouble(obj["normEndX"])
        val normEndY = asDouble(obj["normEndY"])
        val targetName = (obj["targetName"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val isPassword = (obj["isPassword"] as? Boolean) ?: false

        val anchor = if (
            normX != null || normY != null || normRectX != null || normEndX != null ||
            targetName != null || isPassword
        ) {
            BrowserActionAnchor(
                normX = normX,
                normY = normY,
                normRectX = normRectX,
                normRectY = normRectY,
                normRectW = normRectW,
                normRectH = normRectH,
                normEndX = normEndX,
                normEndY = normEndY,
                targetName = targetName,
                isPassword = isPassword,
            )
        } else {
            null
        }

        return ActionParseResult.Success(
            cx = asDouble(obj["cx"]),
            cy = asDouble(obj["cy"]),
            vw = asDouble(obj["vw"]),
            vh = asDouble(obj["vh"]),
            anchor = anchor,
            selectedValue = obj["selectedValue"] as? String,
            selectedLabel = obj["selectedLabel"] as? String,
            scrollY = asLong(obj["scrollY"]),
            scrollHeight = asLong(obj["scrollHeight"]),
            viewportHeight = asLong(obj["viewportHeight"]),
            movedPx = asLong(obj["movedPx"]),
            atTop = obj["atTop"] as? Boolean,
            atBottom = obj["atBottom"] as? Boolean,
            matched = (obj["matched"] as? Boolean) ?: false,
            matchedCondition = obj["matchedCondition"] as? String,
            evalValue = obj["evalValue"] as? String,
            evalValueType = obj["evalValueType"] as? String,
            evalTruncated = obj["evalTruncated"] as? Boolean,
            uploadedFileName = obj["uploadedFileName"] as? String,
            uploadedBytes = asLong(obj["uploadedBytes"]),
        )
    }

    private fun asDouble(value: Any?): Double? = when (value) {
        is Double -> value
        is Float -> value.toDouble()
        is Long -> value.toDouble()
        is Int -> value.toDouble()
        is Number -> value.toDouble()
        else -> null
    }

    private fun asLong(value: Any?): Long? = when (value) {
        is Long -> value
        is Int -> value.toLong()
        is Double -> value.toLong()
        is Number -> value.toLong()
        else -> null
    }
}
