//! Strict whitelist SVG sanitizer for safe zero-WebView rendering via `flutter_svg`.
//!
//! Strips `<script>`, `<foreignObject>`, `<iframe>`, `on*` event attributes,
//! external `href` / `xlink:href` URLs, `javascript:` / `data:` / `file:` URIs,
//! and `@import` / remote `url(...)` references.

use roxmltree::{Document, Node, NodeType};

const MAX_SVG_BYTES: usize = 512 * 1024;
const MAX_SVG_DEPTH: usize = 32;
const MAX_SVG_NODES: usize = 4096;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SanitizedSvg {
    pub svg: String,
    pub view_box: Option<String>,
}

fn is_allowed_tag(tag: &str) -> bool {
    matches!(
        tag,
        "svg"
            | "g"
            | "defs"
            | "symbol"
            | "use"
            | "title"
            | "desc"
            | "path"
            | "circle"
            | "ellipse"
            | "rect"
            | "line"
            | "polyline"
            | "polygon"
            | "text"
            | "tspan"
            | "textPath"
            | "linearGradient"
            | "radialGradient"
            | "stop"
            | "clipPath"
            | "mask"
            | "pattern"
            | "marker"
            | "filter"
            | "feGaussianBlur"
            | "feOffset"
            | "feMerge"
            | "feMergeNode"
            | "feDropShadow"
            | "feColorMatrix"
            | "feBlend"
            | "feComposite"
            | "feFlood"
    )
}

fn is_allowed_attr(name: &str) -> bool {
    // Reject all event handlers unconditionally.
    if name.len() >= 2 && name[..2].eq_ignore_ascii_case("on") {
        return false;
    }
    matches!(
        name,
        "id" | "class"
            | "viewBox"
            | "width"
            | "height"
            | "x"
            | "y"
            | "x1"
            | "y1"
            | "x2"
            | "y2"
            | "cx"
            | "cy"
            | "r"
            | "rx"
            | "ry"
            | "dx"
            | "dy"
            | "d"
            | "points"
            | "fill"
            | "fill-opacity"
            | "fill-rule"
            | "stroke"
            | "stroke-width"
            | "stroke-opacity"
            | "stroke-linecap"
            | "stroke-linejoin"
            | "stroke-dasharray"
            | "stroke-dashoffset"
            | "stroke-miterlimit"
            | "opacity"
            | "transform"
            | "transform-origin"
            | "clip-path"
            | "clip-rule"
            | "mask"
            | "filter"
            | "style"
            | "font-family"
            | "font-size"
            | "font-weight"
            | "font-style"
            | "letter-spacing"
            | "text-anchor"
            | "dominant-baseline"
            | "alignment-baseline"
            | "preserveAspectRatio"
            | "offset"
            | "stop-color"
            | "stop-opacity"
            | "gradientUnits"
            | "gradientTransform"
            | "spreadMethod"
            | "fx"
            | "fy"
            | "markerWidth"
            | "markerHeight"
            | "refX"
            | "refY"
            | "orient"
            | "markerUnits"
            | "marker-start"
            | "marker-mid"
            | "marker-end"
            | "patternUnits"
            | "patternTransform"
            | "stdDeviation"
            | "in"
            | "in2"
            | "result"
            | "mode"
            | "operator"
            | "type"
            | "values"
            | "flood-color"
            | "flood-opacity"
            | "href"
            | "xmlns"
            | "xmlns:xlink"
    )
}

fn contains_forbidden_uri(val: &str) -> bool {
    let lower = val.to_ascii_lowercase();
    let compact: String = lower.chars().filter(|c| !c.is_whitespace()).collect();
    if compact.contains("javascript:")
        || compact.contains("vbscript:")
        || compact.contains("data:")
        || compact.contains("file:")
        || compact.contains("content:")
        || compact.contains("http://")
        || compact.contains("https://")
        || compact.contains("@import")
        || compact.contains("expression(")
    {
        return true;
    }
    // Check `url(...)` references: only allow local fragment `url(#id)`.
    let mut rest = compact.as_str();
    while let Some(pos) = rest.find("url(") {
        rest = &rest[pos + 4..];
        let trimmed = rest.trim_start_matches(['\'', '"']);
        if !trimmed.starts_with('#') {
            return true;
        }
    }
    false
}

fn sanitize_attr_value(name: &str, value: &str) -> Option<String> {
    let trimmed = value.trim();
    if name == "href" {
        // Only internal fragment references like `#grad1` are permitted.
        if trimmed.starts_with('#') && !contains_forbidden_uri(trimmed) {
            return Some(trimmed.to_string());
        }
        return None;
    }
    if contains_forbidden_uri(trimmed) {
        return None;
    }
    Some(trimmed.to_string())
}

fn write_escaped_attr(out: &mut String, val: &str) {
    for ch in val.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '"' => out.push_str("&quot;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            _ => out.push(ch),
        }
    }
}

fn write_escaped_text(out: &mut String, val: &str) {
    for ch in val.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            _ => out.push(ch),
        }
    }
}

fn emit_node(
    node: Node<'_, '_>,
    depth: usize,
    node_count: &mut usize,
    is_root: bool,
    out: &mut String,
) -> Result<(), String> {
    if depth > MAX_SVG_DEPTH {
        return Err("SVG 嵌套层级过深".to_string());
    }
    *node_count += 1;
    if *node_count > MAX_SVG_NODES {
        return Err("SVG 节点数量超过安全上限".to_string());
    }

    match node.node_type() {
        NodeType::Element => {
            let tag = node.tag_name().name();
            if !is_allowed_tag(tag) {
                // Drop forbidden elements (script, foreignObject, iframe, etc.) and their subtree.
                return Ok(());
            }
            out.push('<');
            out.push_str(tag);
            let mut has_xmlns = false;
            let mut has_viewbox = false;
            let mut width_num: Option<f64> = None;
            let mut height_num: Option<f64> = None;

            for attr in node.attributes() {
                let raw_name = attr.name();
                let attr_name = if attr.namespace() == Some("http://www.w3.org/1999/xlink")
                    && raw_name == "href"
                {
                    "href"
                } else {
                    raw_name
                };
                if !is_allowed_attr(attr_name) {
                    continue;
                }
                if let Some(clean) = sanitize_attr_value(attr_name, attr.value()) {
                    if attr_name == "xmlns" {
                        has_xmlns = true;
                    } else if attr_name == "viewBox" {
                        has_viewbox = true;
                    } else if attr_name == "width" {
                        width_num = parse_px(&clean);
                    } else if attr_name == "height" {
                        height_num = parse_px(&clean);
                    }
                    out.push(' ');
                    out.push_str(attr_name);
                    out.push_str("=\"");
                    write_escaped_attr(out, &clean);
                    out.push('"');
                }
            }

            if is_root {
                if !has_xmlns {
                    out.push_str(" xmlns=\"http://www.w3.org/2000/svg\"");
                }
                if !has_viewbox {
                    if let (Some(w), Some(h)) = (width_num, height_num) {
                        if w > 0.0 && h > 0.0 {
                            out.push_str(&format!(" viewBox=\"0 0 {} {}\"", w, h));
                        }
                    }
                }
            }

            let has_children = node.children().any(|c| {
                matches!(c.node_type(), NodeType::Element)
                    || (matches!(c.node_type(), NodeType::Text)
                        && !c.text().unwrap_or("").trim().is_empty())
            });
            if !has_children {
                out.push_str("/>");
                return Ok(());
            }
            out.push('>');
            for child in node.children() {
                emit_node(child, depth + 1, node_count, false, out)?;
            }
            out.push_str("</");
            out.push_str(tag);
            out.push('>');
            Ok(())
        }
        NodeType::Text => {
            if let Some(t) = node.text() {
                if !t.is_empty() {
                    write_escaped_text(out, t);
                }
            }
            Ok(())
        }
        _ => Ok(()),
    }
}

fn parse_px(raw: &str) -> Option<f64> {
    let stripped = raw.trim().trim_end_matches("px").trim();
    let v: f64 = stripped.parse().ok()?;
    if v.is_finite() && v > 0.0 && v <= 100_000.0 {
        Some(v)
    } else {
        None
    }
}

/// Validates and sanitizes an SVG string into safe XML ready for `flutter_svg`.
pub fn sanitize_svg(input: &str) -> Result<SanitizedSvg, String> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Err("SVG 内容为空".to_string());
    }
    if trimmed.len() > MAX_SVG_BYTES {
        return Err("SVG 体积超过 512 KiB 限制".to_string());
    }
    let doc = Document::parse(trimmed).map_err(|e| format!("SVG 语法错误：{}", e))?;
    let root = doc.root_element();
    if root.tag_name().name() != "svg" {
        return Err("根节点必须是 <svg>".to_string());
    }

    let view_box = root
        .attribute("viewBox")
        .map(|v| v.trim().to_string())
        .or_else(|| {
            let w = root.attribute("width").and_then(parse_px)?;
            let h = root.attribute("height").and_then(parse_px)?;
            Some(format!("0 0 {} {}", w, h))
        });

    let mut out = String::with_capacity(trimmed.len().min(65536));
    let mut node_count = 0usize;
    emit_node(root, 0, &mut node_count, true, &mut out)?;
    Ok(SanitizedSvg { svg: out, view_box })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strips_script_events_foreign_object_and_external_href() {
        let dirty = r##"<svg width="100" height="50" onload="alert(1)">
            <script>alert('xss')</script>
            <foreignObject><div>bad</div></foreignObject>
            <a href="javascript:alert(1)"><rect x="0" y="0" width="10" height="10"/></a>
            <use href="https://evil.example/a.svg#x"/>
            <use href="#ok"/>
            <circle cx="25" cy="25" r="20" fill="#B83A4B" onclick="hack()"/>
        </svg>"##;
        let res = sanitize_svg(dirty).expect("sanitized");
        assert!(!res.svg.contains("<script"));
        assert!(!res.svg.contains("foreignObject"));
        assert!(!res.svg.contains("onload"));
        assert!(!res.svg.contains("onclick"));
        assert!(!res.svg.contains("evil.example"));
        assert!(!res.svg.contains("javascript:"));
        assert!(res.svg.contains("href=\"#ok\""));
        assert!(res.svg.contains("<circle"));
        assert_eq!(res.view_box.as_deref(), Some("0 0 100 50"));
    }

    #[test]
    fn rejects_invalid_xml() {
        assert!(sanitize_svg("<svg><rect></svg>").is_err());
    }
}
