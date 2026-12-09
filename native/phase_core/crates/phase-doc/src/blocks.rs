//! Multi-format Markdown + extended AI block parser with 0dp anti-jitter streaming support.
//!
//! Produces deterministic `ParsedBlock` records with exact source byte/UTF-16 ranges so
//! incremental `DocSession` can freeze settled prefixes and only reparse the unsettled tail.

use crate::chart::{parse_chart_spec, parse_simple_yaml};
use crate::diff_parser::parse_diff_block;
use crate::highlight::{IncrementalHighlighter, highlight_code, resolve_ts_language};
use crate::inline::{find_inline_dollar_math, find_inline_double_dollar_math, parse_inlines};
use crate::ir::{
    BlockPayload, CalloutVariant, ChartType, DiagramEngine, FootnoteEntryIR, ListItemIR, MediaKind,
    RenderBlock, TableAlignment, TableCellIR,
};
use crate::svg_sanitize::sanitize_svg;
use crate::utf16::Utf16Index;

const MAX_NESTING_DEPTH: u8 = 4;

#[derive(Debug, Clone)]
pub struct ParsedBlock {
    pub byte_start: usize,
    pub byte_end: usize,
    pub payload: BlockPayload,
    /// True if this block is syntactically complete and cannot be retroactively altered
    /// by subsequent streaming bytes (e.g., closed fence, closed directive, paragraph followed by blank line).
    pub can_settle: bool,
}

#[derive(Debug, Clone, Copy)]
struct LineSlice<'a> {
    start: usize,
    end: usize,
    /// Line content without trailing `\r` / `\n`.
    text: &'a str,
    /// True if this line ended with `\n` in the source.
    has_newline: bool,
}

fn split_lines(src: &str) -> Vec<LineSlice<'_>> {
    let mut lines = Vec::new();
    let mut pos = 0usize;
    for chunk in src.split_inclusive('\n') {
        let end = pos + chunk.len();
        let has_newline = chunk.ends_with('\n');
        let text = chunk.trim_end_matches(['\r', '\n']);
        lines.push(LineSlice {
            start: pos,
            end,
            text,
            has_newline,
        });
        pos = end;
    }
    lines
}

/// Parses a slice of markdown text into blocks.
/// `base_byte_offset` & `base_u16_offset` allow tail-only incremental reparsing.
pub fn parse_blocks(
    src: &str,
    streaming: bool,
    depth: u8,
    live_highlighter: &mut Option<IncrementalHighlighter>,
) -> Vec<ParsedBlock> {
    if src.is_empty() {
        return Vec::new();
    }
    let lines = split_lines(src);
    let mut out = Vec::new();
    let mut i = 0usize;
    let mut collected_footnotes: Vec<(usize, usize, FootnoteEntryIR)> = Vec::new();

    while i < lines.len() {
        let line = lines[i];
        let trimmed = line.text.trim();

        // Skip blank lines
        if trimmed.is_empty() {
            i += 1;
            continue;
        }

        // Flush accumulated footnotes if a non-footnote block starts
        if !collected_footnotes.is_empty() && !is_footnote_def_start(line.text) {
            flush_footnotes(&mut collected_footnotes, &mut out, true);
        }

        // 1. Fenced block (``` or ~~~)
        if let Some((fence_ch, fence_len, info)) = parse_fence_open(line.text) {
            let block_start = line.start;
            i += 1;
            let body_start_line = i;
            let mut closed = false;
            while i < lines.len() {
                if is_fence_close(lines[i].text, fence_ch, fence_len) {
                    closed = true;
                    break;
                }
                i += 1;
            }
            let body_end_line = i;
            let block_end = if closed {
                let end = lines[i].end;
                i += 1;
                end
            } else {
                lines.last().map(|l| l.end).unwrap_or(block_start)
            };

            let raw_body = join_lines(&lines[body_start_line..body_end_line]);
            let is_live_unclosed = streaming && !closed;
            let payload = build_fenced_payload(
                info,
                &raw_body,
                closed,
                streaming,
                is_live_unclosed,
                live_highlighter,
            );
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload,
                can_settle: closed && has_following_boundary(&lines, i),
            });
            continue;
        }

        // 2. Container directives `:::type [title]`
        if let Some((dir_name, dir_arg)) = parse_directive_open(line.text) {
            let block_start = line.start;
            i += 1;
            let body_start = i;
            let mut nest = 1usize;
            let mut closed = false;
            while i < lines.len() {
                let t = lines[i].text.trim();
                if t.starts_with(":::") && t.len() > 3 && !t[3..].trim().is_empty() {
                    nest += 1;
                } else if t == ":::" || (t.starts_with(":::") && t.bytes().all(|b| b == b':')) {
                    nest -= 1;
                    if nest == 0 {
                        closed = true;
                        break;
                    }
                }
                i += 1;
            }
            let body_end = i;
            let block_end = if closed {
                let end = lines[i].end;
                i += 1;
                end
            } else {
                lines.last().map(|l| l.end).unwrap_or(block_start)
            };
            let body_text = join_lines(&lines[body_start..body_end]);
            let payload = build_directive_payload(
                dir_name,
                dir_arg,
                &body_text,
                closed,
                streaming && !closed,
                depth,
            );
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload,
                can_settle: closed && has_following_boundary(&lines, i),
            });
            continue;
        }

        // 3. Standalone top-level `<svg ...>...</svg>` block
        if is_svg_open_line(trimmed) {
            let block_start = line.start;
            let start_line = i;
            let mut closed = trimmed.contains("</svg>");
            if !closed {
                i += 1;
                while i < lines.len() {
                    if lines[i].text.contains("</svg>") {
                        closed = true;
                        i += 1;
                        break;
                    }
                    i += 1;
                }
            } else {
                i += 1;
            }
            let block_end = lines[i - 1].end;
            let raw_svg = join_lines(&lines[start_line..i]);
            let payload = build_svg_payload(&raw_svg, closed, streaming && !closed);
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload,
                can_settle: closed && has_following_boundary(&lines, i),
            });
            continue;
        }

        // 4. HTML `<details>` block
        if let Some(default_open) = parse_details_open(trimmed) {
            let block_start = line.start;
            let start_line = i;
            let mut closed = false;
            let mut depth_det = 0usize;
            while i < lines.len() {
                let t = lines[i].text.trim().to_ascii_lowercase();
                if t.starts_with("<details") {
                    depth_det += 1;
                }
                if t.contains("</details>") {
                    depth_det = depth_det.saturating_sub(1);
                    if depth_det == 0 {
                        closed = true;
                        i += 1;
                        break;
                    }
                }
                i += 1;
            }
            let block_end = lines[i - 1].end;
            let raw = join_lines(&lines[start_line..i]);
            let (summary, inner_body) = extract_details_summary_and_body(&raw);
            let children = if depth < MAX_NESTING_DEPTH && !inner_body.trim().is_empty() {
                to_nested_render_blocks(&inner_body, streaming && !closed, depth + 1)
            } else {
                Vec::new()
            };
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload: BlockPayload::DetailsBlock {
                    summary,
                    default_open,
                    children,
                    closed,
                },
                can_settle: closed && has_following_boundary(&lines, i),
            });
            continue;
        }

        // 5. Display math block (`$$...$$` or `\[...\]`)
        if let Some((math_payload, next_i, closed)) = try_parse_math_block(&lines, i, streaming) {
            let block_start = line.start;
            let block_end = lines[next_i - 1].end;
            i = next_i;
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload: math_payload,
                can_settle: closed && has_following_boundary(&lines, i),
            });
            continue;
        }

        // 6. ATX Heading (`#` .. `######`)
        if let Some((level, heading_text)) = parse_atx_heading(line.text) {
            let inlines = parse_inlines(heading_text);
            let anchor_id = slugify_anchor(heading_text);
            let block_start = line.start;
            let block_end = line.end;
            i += 1;
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload: BlockPayload::Heading {
                    level,
                    text: heading_text.to_string(),
                    inlines,
                    anchor_id,
                },
                can_settle: (!streaming || line.has_newline) && has_following_boundary(&lines, i),
            });
            continue;
        }

        // 7. Thematic break (`---`, `***`, `___`)
        if is_thematic_break(line.text) {
            let block_start = line.start;
            let block_end = line.end;
            i += 1;
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload: BlockPayload::ThematicBreak,
                can_settle: (!streaming || line.has_newline) && has_following_boundary(&lines, i),
            });
            continue;
        }

        // 8. BlockQuote / GitHub Callout (`> ...`)
        if is_blockquote_line(line.text) {
            let block_start = line.start;
            let start_i = i;
            while i < lines.len() && is_blockquote_line(lines[i].text) {
                i += 1;
            }
            let block_end = lines[i - 1].end;
            let stripped_lines: Vec<&str> = lines[start_i..i]
                .iter()
                .map(|l| strip_blockquote_prefix(l.text))
                .collect();
            let can_settle = has_blank_or_non_quote_after(&lines, i);
            let payload =
                build_blockquote_or_callout(&stripped_lines, streaming && !can_settle, depth);
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload,
                can_settle,
            });
            continue;
        }

        // 9. Footnote definition `[^id]: content`
        if is_footnote_def_start(line.text) {
            let (entry, next_i, b_start, b_end) = parse_footnote_def(&lines, i, depth);
            collected_footnotes.push((b_start, b_end, entry));
            i = next_i;
            continue;
        }

        // 10. GFM Pipe Table (header + separator row)
        if i + 1 < lines.len() {
            if let Some(mut alignments) = parse_table_separator(lines[i + 1].text) {
                if looks_like_table_row(line.text) {
                    let block_start = line.start;
                    let raw_headers = split_table_raw_cells(line.text);
                    let col_count = alignments.len().max(raw_headers.len());
                    if alignments.len() < col_count {
                        alignments.resize(col_count, TableAlignment::None);
                    }
                    let header_cells = build_table_cells(raw_headers, col_count);
                    i += 2;
                    let mut rows = Vec::new();
                    while i < lines.len() {
                        let row_line = lines[i];
                        let row_trimmed = row_line.text.trim();
                        if row_trimmed.is_empty()
                            || !looks_like_table_row(row_line.text)
                            || parse_fence_open(row_line.text).is_some()
                            || parse_directive_open(row_line.text).is_some()
                            || parse_atx_heading(row_line.text).is_some()
                            || is_thematic_break(row_line.text)
                            || is_blockquote_line(row_line.text)
                            || is_math_open_line(row_trimmed)
                        {
                            break;
                        }
                        // Streaming anti-jitter: hold back an incomplete trailing data row that lacks
                        // both a newline AND a closing pipe `|` so partial cells don't jump column widths.
                        // Complete rows ending with `|` render immediately so stream close has 0dp delta.
                        let is_last_line = i + 1 == lines.len();
                        if streaming && is_last_line && !row_line.has_newline {
                            if !row_trimmed.ends_with('|') {
                                i += 1;
                                break;
                            }
                        }
                        rows.push(split_table_cells(row_line.text, col_count));
                        i += 1;
                    }
                    let block_end = lines[i - 1].end;
                    out.push(ParsedBlock {
                        byte_start: block_start,
                        byte_end: block_end,
                        payload: BlockPayload::TableBlock {
                            alignments,
                            headers: header_cells,
                            rows,
                            col_count: col_count as u32,
                        },
                        can_settle: has_blank_after(&lines, i),
                    });
                    continue;
                }
            }
        }

        // 11. Lists (unordered, ordered, task list)
        if parse_list_marker(line.text).is_some() {
            let (list_payload, next_i) = parse_list_block(&lines, i, streaming, depth);
            let block_start = line.start;
            let block_end = lines[next_i - 1].end;
            i = next_i;
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload: list_payload,
                can_settle: has_blank_after(&lines, i),
            });
            continue;
        }

        // 12. Paragraph (also checks Setext heading & standalone MediaBlock)
        let block_start = line.start;
        let para_start_i = i;
        let mut setext_level: Option<u8> = None;
        i += 1;
        while i < lines.len() {
            let cur = lines[i].text;
            let cur_trimmed = cur.trim();
            if cur_trimmed.is_empty() {
                break;
            }
            // Check Setext heading underline on single-line or multi-line paragraph
            if let Some(lvl) = parse_setext_underline(cur) {
                setext_level = Some(lvl);
                i += 1;
                break;
            }
            // Interrupt paragraph on explicit block openers
            if parse_fence_open(cur).is_some()
                || parse_directive_open(cur).is_some()
                || is_svg_open_line(cur_trimmed)
                || parse_details_open(cur_trimmed).is_some()
                || parse_atx_heading(cur).is_some()
                || is_thematic_break(cur)
                || is_blockquote_line(cur)
                || is_footnote_def_start(cur)
                || is_math_open_line(cur_trimmed)
                || parse_list_marker(cur).is_some()
            {
                break;
            }
            // Interrupt if next line starts a table
            if i + 1 < lines.len()
                && looks_like_table_row(cur)
                && parse_table_separator(lines[i + 1].text).is_some()
            {
                break;
            }
            i += 1;
        }
        let para_end_line = if setext_level.is_some() { i - 1 } else { i };
        let block_end = lines[i - 1].end;
        let para_text = join_lines(&lines[para_start_i..para_end_line]);

        if let Some(level) = setext_level {
            let heading_text = para_text.trim();
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload: BlockPayload::Heading {
                    level,
                    text: heading_text.to_string(),
                    inlines: parse_inlines(heading_text),
                    anchor_id: slugify_anchor(heading_text),
                },
                can_settle: has_following_boundary(&lines, i),
            });
        } else if let Some(media) = try_parse_standalone_media(para_text.trim()) {
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload: media,
                can_settle: has_blank_after(&lines, i),
            });
        } else {
            let inlines = parse_inlines(&para_text);
            out.push(ParsedBlock {
                byte_start: block_start,
                byte_end: block_end,
                payload: BlockPayload::Paragraph {
                    text: para_text,
                    inlines,
                },
                // Paragraph can only settle once followed by a blank line or another block (otherwise
                // the next streamed line might append to it or turn it into a Setext heading / table!).
                can_settle: has_blank_after(&lines, i),
            });
        }
    }

    if !collected_footnotes.is_empty() {
        flush_footnotes(&mut collected_footnotes, &mut out, !streaming);
    }

    out
}

fn flush_footnotes(
    collected: &mut Vec<(usize, usize, FootnoteEntryIR)>,
    out: &mut Vec<ParsedBlock>,
    can_settle: bool,
) {
    if collected.is_empty() {
        return;
    }
    let byte_start = collected.first().unwrap().0;
    let byte_end = collected.last().unwrap().1;
    let entries = collected.drain(..).map(|(_, _, e)| e).collect();
    out.push(ParsedBlock {
        byte_start,
        byte_end,
        payload: BlockPayload::FootnoteList { entries },
        can_settle,
    });
}

fn has_following_boundary(lines: &[LineSlice<'_>], next_i: usize) -> bool {
    next_i < lines.len()
}

fn has_blank_after(lines: &[LineSlice<'_>], next_i: usize) -> bool {
    next_i < lines.len() && lines[next_i].text.trim().is_empty()
}

fn has_blank_or_non_quote_after(lines: &[LineSlice<'_>], next_i: usize) -> bool {
    next_i < lines.len() && !is_blockquote_line(lines[next_i].text)
}

fn join_lines(lines: &[LineSlice<'_>]) -> String {
    if lines.is_empty() {
        return String::new();
    }
    let total_len: usize = lines.iter().map(|l| l.text.len() + 1).sum();
    let mut s = String::with_capacity(total_len);
    for (idx, l) in lines.iter().enumerate() {
        if idx > 0 {
            s.push('\n');
        }
        s.push_str(l.text);
    }
    s
}

/// Anti-jitter code normalization: strips trailing empty line & partial closing fence prefix
/// (`` ` `` / `` `` `` / `~` / `~~`) while unclosed so block height stays strictly monotonic (0dp close).
pub fn normalize_code_anti_jitter(raw: &str, closed: bool) -> String {
    let mut text = raw.replace("\r\n", "\n").replace('\r', "\n");
    if closed {
        while text.ends_with('\n') {
            text.pop();
        }
        return text;
    }
    // Unclosed streaming code block: strip lone trailing newline or partial closing fence line.
    if text.ends_with('\n') {
        text.pop();
    }
    if let Some(last_nl) = text.rfind('\n') {
        let last_line = text[last_nl + 1..].trim();
        if last_line == "`" || last_line == "``" || last_line == "~" || last_line == "~~" {
            text.truncate(last_nl);
        }
    } else {
        let trimmed = text.trim();
        if trimmed == "`" || trimmed == "``" || trimmed == "~" || trimmed == "~~" {
            text.clear();
        }
    }
    text
}

fn build_fenced_payload(
    info: &str,
    raw_body: &str,
    closed: bool,
    streaming: bool,
    is_live_unclosed: bool,
    live_highlighter: &mut Option<IncrementalHighlighter>,
) -> BlockPayload {
    let mut parts = info.trim().splitn(2, char::is_whitespace);
    let lang_raw = parts.next().unwrap_or("").trim();
    let meta = parts.next().unwrap_or("").trim().to_string();
    let lang_lower = lang_raw.to_ascii_lowercase();

    match lang_lower.as_str() {
        "mermaid" => {
            let source = normalize_code_anti_jitter(raw_body, closed);
            let diagram_type = sniff_mermaid_type(&source);
            let valid = closed && !source.trim().is_empty();
            BlockPayload::DiagramBlock {
                engine: DiagramEngine::Mermaid,
                diagram_type,
                source,
                view_box: None,
                valid,
                error_hint: if closed && !valid {
                    Some("Mermaid 图表源码为空".to_string())
                } else {
                    None
                },
                closed,
            }
        }
        "svg" => {
            let source = normalize_code_anti_jitter(raw_body, closed);
            build_svg_payload(&source, closed, is_live_unclosed)
        }
        "chart" => {
            let source = normalize_code_anti_jitter(raw_body, closed);
            build_chart_payload(&source, closed, is_live_unclosed)
        }
        "diff" | "patch" => {
            let source = normalize_code_anti_jitter(raw_body, closed);
            let parsed = parse_diff_block(&source);
            BlockPayload::DiffBlock {
                file_path: parsed.file_path,
                hunks: parsed.hunks,
                raw_source: source,
                additions: parsed.additions,
                deletions: parsed.deletions,
                closed,
            }
        }
        "math" | "latex" | "tex" => {
            let latex = normalize_code_anti_jitter(raw_body, closed);
            BlockPayload::MathBlock { latex, closed }
        }
        other if other == "widget" || other.starts_with("widget:") => {
            let source = normalize_code_anti_jitter(raw_body, closed);
            let widget_name = other
                .strip_prefix("widget:")
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| meta.trim());
            let name = if widget_name.is_empty() {
                "card"
            } else {
                widget_name
            };
            build_directive_payload(name, "", &source, closed, is_live_unclosed, 0)
        }
        _ => {
            let code = normalize_code_anti_jitter(raw_body, closed);
            let line_count = if code.is_empty() {
                0
            } else {
                code.bytes().filter(|&b| b == b'\n').count() as u32 + 1
            };
            let highlights = if code.is_empty() {
                Vec::new()
            } else if is_live_unclosed {
                // Use stateful incremental tree-sitter highlighter on live code blocks!
                if let Some(ts_lang) = resolve_ts_language(Some(lang_raw)) {
                    let reuse = live_highlighter
                        .as_ref()
                        .map(|h| h.lang() == ts_lang)
                        .unwrap_or(false);
                    if !reuse {
                        *live_highlighter = IncrementalHighlighter::new(ts_lang);
                    }
                    if let Some(hl) = live_highlighter.as_mut() {
                        hl.update(&code)
                    } else {
                        highlight_code(if lang_raw.is_empty() { None } else { Some(lang_raw) }, &code)
                    }
                } else {
                    highlight_code(if lang_raw.is_empty() { None } else { Some(lang_raw) }, &code)
                }
            } else if streaming {
                // Closed code block inside an active streaming session -> highlight immediately
                highlight_code(if lang_raw.is_empty() { None } else { Some(lang_raw) }, &code)
            } else {
                // Historical full parse: defer tree-sitter highlighting until the code block
                // actually mounts into the viewport (ChatCodeBlock calls highlightCodeSync on-demand,
                // backed by Rust LRU cache), making opening 1000+ message threads ~20x faster!
                Vec::new()
            };
            BlockPayload::CodeBlock {
                lang: lang_raw.to_string(),
                meta,
                code,
                line_count,
                closed,
                highlights,
            }
        }
    }
}

fn build_svg_payload(raw_svg: &str, closed: bool, is_live_unclosed: bool) -> BlockPayload {
    if is_live_unclosed || !closed {
        return BlockPayload::DiagramBlock {
            engine: DiagramEngine::Svg,
            diagram_type: "svg".to_string(),
            source: raw_svg.to_string(),
            view_box: None,
            valid: false,
            error_hint: None,
            closed: false,
        };
    }
    match sanitize_svg(raw_svg) {
        Ok(clean) => BlockPayload::DiagramBlock {
            engine: DiagramEngine::Svg,
            diagram_type: "svg".to_string(),
            source: clean.svg,
            view_box: clean.view_box,
            valid: true,
            error_hint: None,
            closed: true,
        },
        Err(err) => BlockPayload::DiagramBlock {
            engine: DiagramEngine::Svg,
            diagram_type: "svg".to_string(),
            source: raw_svg.to_string(),
            view_box: None,
            valid: false,
            error_hint: Some(err),
            closed: true,
        },
    }
}

fn build_chart_payload(raw_source: &str, closed: bool, is_live_unclosed: bool) -> BlockPayload {
    if is_live_unclosed || !closed {
        return BlockPayload::ChartBlock {
            chart_type: ChartType::Line,
            title: None,
            x_label: None,
            y_label: None,
            categories: Vec::new(),
            series: Vec::new(),
            valid: false,
            error_hint: None,
            raw_source: raw_source.to_string(),
            closed: false,
        };
    }
    match parse_chart_spec(raw_source) {
        Ok(c) => BlockPayload::ChartBlock {
            chart_type: c.chart_type,
            title: c.title,
            x_label: c.x_label,
            y_label: c.y_label,
            categories: c.categories,
            series: c.series,
            valid: true,
            error_hint: None,
            raw_source: raw_source.to_string(),
            closed: true,
        },
        Err(err) => BlockPayload::ChartBlock {
            chart_type: ChartType::Line,
            title: None,
            x_label: None,
            y_label: None,
            categories: Vec::new(),
            series: Vec::new(),
            valid: false,
            error_hint: Some(err),
            raw_source: raw_source.to_string(),
            closed: true,
        },
    }
}

fn build_directive_payload(
    name: &str,
    arg: &str,
    body: &str,
    closed: bool,
    is_live_unclosed: bool,
    depth: u8,
) -> BlockPayload {
    let lower = name.to_ascii_lowercase();
    if let Some(variant) = parse_callout_variant(&lower) {
        let title = if arg.trim().is_empty() {
            None
        } else {
            Some(arg.trim().to_string())
        };
        let children = if depth < MAX_NESTING_DEPTH {
            to_nested_render_blocks(body, is_live_unclosed, depth + 1)
        } else {
            Vec::new()
        };
        return BlockPayload::Callout {
            variant,
            title,
            children,
        };
    }
    if lower == "details" || lower == "collapse" {
        let summary = if arg.trim().is_empty() {
            "展开详情".to_string()
        } else {
            arg.trim().to_string()
        };
        let children = if depth < MAX_NESTING_DEPTH {
            to_nested_render_blocks(body, is_live_unclosed, depth + 1)
        } else {
            Vec::new()
        };
        return BlockPayload::DetailsBlock {
            summary,
            default_open: false,
            children,
            closed,
        };
    }
    if lower == "chart" {
        return build_chart_payload(body, closed, is_live_unclosed);
    }
    // Structured interactive widgets: card, steps, metrics, compare (or unknown fallback)
    if is_live_unclosed || !closed {
        return BlockPayload::WidgetBlock {
            widget_type: lower,
            props_json: String::new(),
            fallback_text: body.to_string(),
            valid: false,
            error_hint: None,
            closed: false,
        };
    }
    let parsed_val = if body.trim().starts_with('{') || body.trim().starts_with('[') {
        serde_json::from_str::<serde_json::Value>(body.trim()).map_err(|e| e.to_string())
    } else {
        parse_simple_yaml(body.trim())
    };
    let is_known_widget = matches!(lower.as_str(), "card" | "steps" | "metrics" | "compare");
    match parsed_val {
        Ok(mut val) if is_known_widget => {
            if !arg.trim().is_empty() {
                if let Some(map) = val.as_object_mut() {
                    map.entry("title".to_string())
                        .or_insert_with(|| serde_json::Value::String(arg.trim().to_string()));
                }
            }
            let props_json = serde_json::to_string(&val).unwrap_or_default();
            BlockPayload::WidgetBlock {
                widget_type: lower,
                props_json,
                fallback_text: body.to_string(),
                valid: true,
                error_hint: None,
                closed: true,
            }
        }
        Ok(_) => BlockPayload::WidgetBlock {
            widget_type: lower,
            props_json: String::new(),
            fallback_text: body.to_string(),
            valid: false,
            error_hint: Some("暂不支持的容器类型，已按源码展示".to_string()),
            closed: true,
        },
        Err(err) => BlockPayload::WidgetBlock {
            widget_type: lower,
            props_json: String::new(),
            fallback_text: body.to_string(),
            valid: false,
            error_hint: Some(format!("容器数据格式错误：{}", err)),
            closed: true,
        },
    }
}

fn to_nested_render_blocks(body: &str, streaming: bool, depth: u8) -> Vec<RenderBlock> {
    let idx = Utf16Index::new(body);
    let mut none_hl = None;
    let parsed = parse_blocks(body, streaming, depth, &mut none_hl);
    parsed
        .into_iter()
        .enumerate()
        .map(|(k, b)| RenderBlock {
            block_id: ((depth as u64) << 40) | (k as u64 + 1),
            rev: 1,
            settled: !streaming,
            source_u16_start: idx.byte_to_u16(b.byte_start),
            source_u16_end: idx.byte_to_u16(b.byte_end),
            payload: b.payload,
        })
        .collect()
}

fn sniff_mermaid_type(source: &str) -> String {
    for line in source.lines() {
        let t = line.trim();
        if t.is_empty() || t.starts_with("%%") {
            continue;
        }
        let head = t.split_whitespace().next().unwrap_or("");
        let lower = head.to_ascii_lowercase();
        if lower.starts_with("flowchart") || lower == "graph" {
            return "flowchart".to_string();
        }
        if lower.starts_with("sequencediagram") {
            return "sequence".to_string();
        }
        if lower.starts_with("statediagram") {
            return "state".to_string();
        }
        if lower.starts_with("classdiagram") {
            return "class".to_string();
        }
        if lower.starts_with("erdiagram") {
            return "er".to_string();
        }
        if lower.starts_with("gantt") {
            return "gantt".to_string();
        }
        if lower.starts_with("mindmap") {
            return "mindmap".to_string();
        }
        if lower.starts_with("pie") {
            return "pie".to_string();
        }
        if lower.starts_with("timeline") {
            return "timeline".to_string();
        }
        if lower.starts_with("gitgraph") {
            return "gitGraph".to_string();
        }
        if lower.starts_with("xychart") {
            return "xychart".to_string();
        }
        return "mermaid".to_string();
    }
    "mermaid".to_string()
}

fn parse_fence_open(line: &str) -> Option<(u8, usize, &str)> {
    let lead_spaces = line.bytes().take_while(|&b| b == b' ').count();
    if lead_spaces > 3 {
        return None;
    }
    let rest = &line[lead_spaces..];
    let first = *rest.as_bytes().first()?;
    if first != b'`' && first != b'~' {
        return None;
    }
    let fence_len = rest.bytes().take_while(|&b| b == first).count();
    if fence_len < 3 {
        return None;
    }
    let info = &rest[fence_len..];
    // Backtick info string cannot contain backticks (CommonMark rule).
    if first == b'`' && info.contains('`') {
        return None;
    }
    Some((first, fence_len, info))
}

fn is_fence_close(line: &str, fence_ch: u8, min_len: usize) -> bool {
    let lead_spaces = line.bytes().take_while(|&b| b == b' ').count();
    if lead_spaces > 3 {
        return false;
    }
    let rest = line[lead_spaces..].trim_end();
    if rest.len() < min_len {
        return false;
    }
    rest.bytes().all(|b| b == fence_ch)
}

fn parse_directive_open(line: &str) -> Option<(&str, &str)> {
    let trimmed = line.trim();
    if !trimmed.starts_with(":::") {
        return None;
    }
    let after = trimmed.trim_start_matches(':').trim();
    if after.is_empty() {
        return None;
    }
    let mut parts = after.splitn(2, char::is_whitespace);
    let name = parts.next()?.trim();
    if !name
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    {
        return None;
    }
    let arg = parts.next().unwrap_or("").trim();
    Some((name, arg))
}

fn is_svg_open_line(trimmed: &str) -> bool {
    trimmed.starts_with("<svg")
        && trimmed
            .as_bytes()
            .get(4)
            .map(|&b| b.is_ascii_whitespace() || b == b'>')
            .unwrap_or(false)
}

fn parse_details_open(trimmed: &str) -> Option<bool> {
    let lower = trimmed.to_ascii_lowercase();
    if !lower.starts_with("<details") {
        return None;
    }
    let after = lower.as_bytes().get(8)?;
    if !(*after == b'>' || after.is_ascii_whitespace()) {
        return None;
    }
    let close_gt = lower.find('>')?;
    let attrs = &lower[8..close_gt];
    let is_open = attrs.split_whitespace().any(|tok| {
        tok == "open" || tok.starts_with("open=")
    });
    Some(is_open)
}

fn extract_details_summary_and_body(raw: &str) -> (String, String) {
    let mut work = raw.trim();
    // Strip outer <details ...> and optional </details>
    if let Some(gt) = work.find('>') {
        work = &work[gt + 1..];
    }
    let lower_work = work.to_ascii_lowercase();
    if let Some(end_idx) = lower_work.rfind("</details>") {
        work = &work[..end_idx];
    }
    let lower_inner = work.to_ascii_lowercase();
    if let (Some(s_start), Some(s_end)) = (lower_inner.find("<summary"), lower_inner.find("</summary>")) {
        if let Some(rel_gt) = work[s_start..s_end].find('>') {
            let summary = work[s_start + rel_gt + 1..s_end].trim().to_string();
            let before = work[..s_start].trim();
            let after = work[s_end + "</summary>".len()..].trim();
            let body = if before.is_empty() {
                after.to_string()
            } else {
                format!("{}\n{}", before, after)
            };
            return (
                if summary.is_empty() {
                    "展开详情".to_string()
                } else {
                    summary
                },
                body,
            );
        }
    }
    ("展开详情".to_string(), work.trim().to_string())
}

fn is_math_open_line(trimmed: &str) -> bool {
    trimmed.starts_with("$$") || trimmed.starts_with("\\[")
}

fn try_parse_math_block(
    lines: &[LineSlice<'_>],
    start_i: usize,
    streaming: bool,
) -> Option<(BlockPayload, usize, bool)> {
    let trimmed = lines[start_i].text.trim();
    if trimmed.starts_with("$$") {
        let rest = &trimmed[2..];
        // Single-line `$$ E = mc^2 $$` (only a standalone display block if no trailing prose follows!)
        if let Some(close_pos) = rest.find("$$") {
            if !rest[close_pos + 2..].trim().is_empty() {
                return None;
            }
            let latex = rest[..close_pos].trim().to_string();
            return Some((
                BlockPayload::MathBlock {
                    latex,
                    closed: true,
                },
                start_i + 1,
                true,
            ));
        }
        let mut i = start_i + 1;
        let mut closed = false;
        let mut buf = String::new();
        if !rest.trim().is_empty() {
            buf.push_str(rest.trim());
        }
        while i < lines.len() {
            let lt = lines[i].text.trim();
            if let Some(pos) = lt.find("$$") {
                let before = lt[..pos].trim();
                if !before.is_empty() {
                    if !buf.is_empty() {
                        buf.push('\n');
                    }
                    buf.push_str(before);
                }
                closed = true;
                i += 1;
                break;
            }
            if !buf.is_empty() {
                buf.push('\n');
            }
            buf.push_str(lines[i].text);
            i += 1;
        }
        let is_closed = closed || !streaming;
        return Some((
            BlockPayload::MathBlock {
                latex: buf.trim().to_string(),
                closed: is_closed && closed,
            },
            i,
            closed,
        ));
    }

    if trimmed.starts_with("\\[") {
        let rest = &trimmed[2..];
        if let Some(close_pos) = rest.find("\\]") {
            if !rest[close_pos + 2..].trim().is_empty() {
                return None;
            }
            let latex = rest[..close_pos].trim().to_string();
            return Some((
                BlockPayload::MathBlock {
                    latex,
                    closed: true,
                },
                start_i + 1,
                true,
            ));
        }
        let mut i = start_i + 1;
        let mut closed = false;
        let mut buf = String::new();
        if !rest.trim().is_empty() {
            buf.push_str(rest.trim());
        }
        while i < lines.len() {
            let lt = lines[i].text.trim();
            if let Some(pos) = lt.find("\\]") {
                let before = lt[..pos].trim();
                if !before.is_empty() {
                    if !buf.is_empty() {
                        buf.push('\n');
                    }
                    buf.push_str(before);
                }
                closed = true;
                i += 1;
                break;
            }
            if !buf.is_empty() {
                buf.push('\n');
            }
            buf.push_str(lines[i].text);
            i += 1;
        }
        return Some((
            BlockPayload::MathBlock {
                latex: buf.trim().to_string(),
                closed,
            },
            i,
            closed,
        ));
    }
    None
}

fn parse_atx_heading(line: &str) -> Option<(u8, &str)> {
    let lead = line.bytes().take_while(|&b| b == b' ').count();
    if lead > 3 {
        return None;
    }
    let rest = &line[lead..];
    let hashes = rest.bytes().take_while(|&b| b == b'#').count();
    if hashes == 0 || hashes > 6 {
        return None;
    }
    let after = &rest[hashes..];
    if !after.is_empty() && !after.starts_with(' ') && !after.starts_with('\t') {
        return None;
    }
    let title = after.trim().trim_end_matches('#').trim();
    Some((hashes as u8, title))
}

fn parse_setext_underline(line: &str) -> Option<u8> {
    let lead = line.bytes().take_while(|&b| b == b' ').count();
    if lead > 3 {
        return None;
    }
    let trimmed = line[lead..].trim_end();
    if trimmed.len() < 2 {
        return None;
    }
    if trimmed.bytes().all(|b| b == b'=') {
        return Some(1);
    }
    if trimmed.bytes().all(|b| b == b'-') {
        return Some(2);
    }
    None
}

fn is_thematic_break(line: &str) -> bool {
    let lead = line.bytes().take_while(|&b| b == b' ').count();
    if lead > 3 {
        return false;
    }
    let rest = line[lead..].trim();
    let mut marker: Option<u8> = None;
    let mut count = 0usize;
    for b in rest.bytes() {
        if b == b' ' || b == b'\t' {
            continue;
        }
        if b == b'-' || b == b'*' || b == b'_' {
            match marker {
                None => {
                    marker = Some(b);
                    count = 1;
                }
                Some(m) if m == b => count += 1,
                _ => return false,
            }
        } else {
            return false;
        }
    }
    count >= 3
}

fn is_blockquote_line(line: &str) -> bool {
    let lead = line.bytes().take_while(|&b| b == b' ').count();
    lead <= 3 && line[lead..].starts_with('>')
}

fn strip_blockquote_prefix(line: &str) -> &str {
    let lead = line.bytes().take_while(|&b| b == b' ').count();
    let after = &line[lead + 1..];
    after.strip_prefix(' ').unwrap_or(after)
}

fn parse_callout_variant(raw: &str) -> Option<CalloutVariant> {
    match raw.to_ascii_lowercase().as_str() {
        "note" | "info" => Some(CalloutVariant::Note),
        "tip" => Some(CalloutVariant::Tip),
        "important" => Some(CalloutVariant::Important),
        "warning" => Some(CalloutVariant::Warning),
        "caution" | "danger" | "error" => Some(CalloutVariant::Caution),
        _ => None,
    }
}

fn build_blockquote_or_callout(lines: &[&str], streaming: bool, depth: u8) -> BlockPayload {
    if let Some(first) = lines.first() {
        let trimmed = first.trim();
        if let Some(rest) = trimmed.strip_prefix("[!") {
            if let Some(close_bracket) = rest.find(']') {
                let kind_str = rest[..close_bracket].trim();
                if let Some(variant) = parse_callout_variant(kind_str) {
                    let custom_title = rest[close_bracket + 1..].trim();
                    let title = if custom_title.is_empty() {
                        None
                    } else {
                        Some(custom_title.to_string())
                    };
                    let body = lines[1..].join("\n");
                    let children = if depth < MAX_NESTING_DEPTH && !body.trim().is_empty() {
                        to_nested_render_blocks(&body, streaming, depth + 1)
                    } else {
                        Vec::new()
                    };
                    return BlockPayload::Callout {
                        variant,
                        title,
                        children,
                    };
                }
            }
        }
    }
    let body = lines.join("\n");
    let children = if depth < MAX_NESTING_DEPTH {
        to_nested_render_blocks(&body, streaming, depth + 1)
    } else {
        vec![RenderBlock {
            block_id: 1,
            rev: 1,
            settled: !streaming,
            source_u16_start: 0,
            source_u16_end: crate::utf16::str_u16_len(&body),
            payload: BlockPayload::Paragraph {
                inlines: parse_inlines(&body),
                text: body,
            },
        }]
    };
    BlockPayload::BlockQuote { children }
}

fn is_footnote_def_start(line: &str) -> bool {
    let trimmed = line.trim_start();
    if !trimmed.starts_with("[^") {
        return false;
    }
    if let Some(end) = trimmed.find("]:") {
        let id = &trimmed[2..end];
        !id.is_empty() && !id.bytes().any(|b| b.is_ascii_whitespace() || b == b'[')
    } else {
        false
    }
}

fn parse_footnote_def(
    lines: &[LineSlice<'_>],
    start_i: usize,
    depth: u8,
) -> (FootnoteEntryIR, usize, usize, usize) {
    let line = lines[start_i];
    let trimmed = line.text.trim_start();
    let end = trimmed.find("]:").unwrap();
    let id = trimmed[2..end].to_string();
    let first_body = trimmed[end + 2..].trim();
    let mut body_lines = Vec::new();
    if !first_body.is_empty() {
        body_lines.push(first_body.to_string());
    }
    let mut i = start_i + 1;
    while i < lines.len() {
        let cur = lines[i].text;
        if cur.starts_with("    ") || cur.starts_with('\t') {
            body_lines.push(cur.trim().to_string());
            i += 1;
        } else {
            break;
        }
    }
    let full_text = body_lines.join("\n");
    let url = extract_first_url(&full_text);
    let children = if depth < MAX_NESTING_DEPTH && !full_text.is_empty() {
        to_nested_render_blocks(&full_text, false, depth + 1)
    } else {
        Vec::new()
    };
    let entry = FootnoteEntryIR {
        label: id.clone(),
        id,
        url,
        text: full_text,
        children,
    };
    (entry, i, line.start, lines[i - 1].end)
}

fn extract_first_url(text: &str) -> Option<String> {
    let pos = text.find("https://").or_else(|| text.find("http://"))?;
    let rest = &text[pos..];
    let end = rest
        .find(|c: char| c.is_whitespace() || matches!(c, ')' | ']' | '>' | '"' | '\''))
        .unwrap_or(rest.len());
    if end > 8 {
        Some(rest[..end].to_string())
    } else {
        None
    }
}

fn looks_like_table_row(line: &str) -> bool {
    line.contains('|')
}

fn parse_table_separator(line: &str) -> Option<Vec<TableAlignment>> {
    let trimmed = line.trim();
    if !trimmed.contains('-') || !trimmed.contains('|') {
        return None;
    }
    // Only table separator tokens (`|`, `-`, `:`, whitespace) may appear on this line.
    if !trimmed
        .bytes()
        .all(|b| matches!(b, b'|' | b'-' | b':' | b' ' | b'\t'))
    {
        return None;
    }
    let inner = trimmed.strip_prefix('|').unwrap_or(trimmed);
    let inner = inner.strip_suffix('|').unwrap_or(inner);
    let mut aligns = Vec::new();
    for cell in inner.split('|') {
        let c = cell.trim();
        if c.is_empty() {
            // Tolerate accidental double-pipe `||` typos from LLMs (e.g. `|:---|:---:||---:|`).
            continue;
        }
        let left = c.starts_with(':');
        let right = c.ends_with(':');
        let core = c.strip_prefix(':').unwrap_or(c);
        let core = core.strip_suffix(':').unwrap_or(core);
        if core.is_empty() || !core.bytes().all(|b| b == b'-') {
            return None;
        }
        let align = match (left, right) {
            (true, true) => TableAlignment::Center,
            (true, false) => TableAlignment::Left,
            (false, true) => TableAlignment::Right,
            (false, false) => TableAlignment::None,
        };
        aligns.push(align);
    }
    if aligns.is_empty() {
        None
    } else {
        Some(aligns)
    }
}

fn split_table_raw_cells(line: &str) -> Vec<String> {
    let trimmed = line.trim();
    let stripped = trimmed.strip_prefix('|').unwrap_or(trimmed);
    let stripped = if stripped.ends_with('|') && !stripped.ends_with("\\|") {
        &stripped[..stripped.len() - 1]
    } else {
        stripped
    };

    let bytes = stripped.as_bytes();
    let len = bytes.len();
    let mut raw_cells = Vec::new();
    let mut cur = String::new();
    let mut i = 0usize;
    let mut code_ticks = 0usize;

    while i < len {
        let b = bytes[i];
        if b == b'\\' && code_ticks == 0 && i + 1 < len {
            if bytes[i + 1] == b'|' {
                cur.push('|');
                i += 2;
                continue;
            }
            cur.push('\\');
            i += 1;
            continue;
        }
        if b == b'`' {
            let run_start = i;
            while i < len && bytes[i] == b'`' {
                cur.push('`');
                i += 1;
            }
            let run_len = i - run_start;
            if code_ticks == 0 {
                code_ticks = run_len;
            } else if run_len == code_ticks {
                code_ticks = 0;
            }
            continue;
        }
        // Keep pipes inside inline math (`$|x|$` or `$$|x|$$`) intact without breaking `$100 | $200` prices.
        if b == b'$' && code_ticks == 0 {
            let math_end = if i + 1 < len && bytes[i + 1] == b'$' {
                find_inline_double_dollar_math(stripped, i, len).map(|(_, close_end)| close_end)
            } else {
                find_inline_dollar_math(stripped, i, len).map(|(_, close_end)| close_end)
            };
            if let Some(close_end) = math_end {
                cur.push_str(&stripped[i..close_end]);
                i = close_end;
                continue;
            }
        }
        if b == b'|' && code_ticks == 0 {
            raw_cells.push(cur.trim().to_string());
            cur.clear();
            i += 1;
            continue;
        }
        let ch = stripped[i..].chars().next().unwrap();
        cur.push(ch);
        i += ch.len_utf8();
    }
    raw_cells.push(cur.trim().to_string());
    raw_cells
}

fn build_table_cells(raw_cells: Vec<String>, col_count: usize) -> Vec<TableCellIR> {
    let mut cells = Vec::with_capacity(col_count);
    for idx in 0..col_count {
        let text = raw_cells.get(idx).cloned().unwrap_or_default();
        let inlines = parse_inlines(&text);
        cells.push(TableCellIR { text, inlines });
    }
    cells
}

fn split_table_cells(line: &str, col_count: usize) -> Vec<TableCellIR> {
    build_table_cells(split_table_raw_cells(line), col_count)
}

#[derive(Debug, Clone, Copy)]
struct ListMarker<'a> {
    indent: usize,
    ordered: bool,
    ordinal: u32,
    content: &'a str,
    checked: Option<bool>,
}

fn parse_list_marker(line: &str) -> Option<ListMarker<'_>> {
    let indent = line.bytes().take_while(|&b| b == b' ').count();
    let rest = &line[indent..];
    let bytes = rest.as_bytes();
    if bytes.is_empty() {
        return None;
    }
    // Unordered: `- `, `* `, `+ `
    if matches!(bytes[0], b'-' | b'*' | b'+')
        && bytes.get(1).map(|&b| b == b' ' || b == b'\t').unwrap_or(false)
    {
        let body = rest[2..].trim_start();
        let (checked, content) = parse_task_checkbox(body);
        return Some(ListMarker {
            indent,
            ordered: false,
            ordinal: 0,
            content,
            checked,
        });
    }
    // Ordered: `1. ` or `1) `
    let digits = bytes.iter().take_while(|&&b| b.is_ascii_digit()).count();
    if digits > 0 && digits <= 9 && digits + 1 < bytes.len() {
        if matches!(bytes[digits], b'.' | b')') && (bytes[digits + 1] == b' ' || bytes[digits + 1] == b'\t') {
            if let Ok(num) = rest[..digits].parse::<u32>() {
                let body = rest[digits + 2..].trim_start();
                let (checked, content) = parse_task_checkbox(body);
                return Some(ListMarker {
                    indent,
                    ordered: true,
                    ordinal: num,
                    content,
                    checked,
                });
            }
        }
    }
    None
}

fn parse_task_checkbox(body: &str) -> (Option<bool>, &str) {
    if let Some(rest) = body.strip_prefix("[ ] ") {
        (Some(false), rest)
    } else if let Some(rest) = body.strip_prefix("[x] ").or_else(|| body.strip_prefix("[X] ")) {
        (Some(true), rest)
    } else {
        (None, body)
    }
}

fn parse_list_block(
    lines: &[LineSlice<'_>],
    start_i: usize,
    _streaming: bool,
    _depth: u8,
) -> (BlockPayload, usize) {
    let first = parse_list_marker(lines[start_i].text).unwrap();
    let root_indent = first.indent;
    let ordered = first.ordered;
    let start = if ordered { first.ordinal } else { 1 };
    let mut items: Vec<ListItemIR> = Vec::new();
    let mut i = start_i;

    while i < lines.len() {
        let line = lines[i].text;
        if line.trim().is_empty() {
            // Loose list: peek ahead to see if another list item continues at same or deeper indent
            if i + 1 < lines.len() {
                if let Some(next_m) = parse_list_marker(lines[i + 1].text) {
                    if next_m.indent > root_indent || next_m.ordered == ordered {
                        i += 1;
                        continue;
                    }
                }
            }
            break;
        }
        if let Some(m) = parse_list_marker(line) {
            // Switch from ordered to unordered at root indent splits into a separate list
            if m.indent <= root_indent && m.ordered != ordered && !items.is_empty() {
                break;
            }
            let item_depth = ((m.indent.saturating_sub(root_indent)) / 2).min(4) as u8;
            let mut text = m.content.to_string();
            i += 1;
            // Collect indented continuation lines belonging to this list item
            while i < lines.len() {
                let cont = lines[i].text;
                let cont_trimmed = cont.trim();
                if cont_trimmed.is_empty() {
                    break;
                }
                if parse_list_marker(cont).is_some()
                    || parse_fence_open(cont).is_some()
                    || parse_atx_heading(cont).is_some()
                    || is_thematic_break(cont)
                    || is_blockquote_line(cont)
                    || parse_directive_open(cont).is_some()
                {
                    break;
                }
                let cont_indent = cont.bytes().take_while(|&b| b == b' ').count();
                if cont_indent >= m.indent + 2 {
                    text.push(' ');
                    text.push_str(cont_trimmed);
                    i += 1;
                } else {
                    break;
                }
            }
            let inlines = parse_inlines(&text);
            items.push(ListItemIR {
                depth: item_depth,
                ordinal: if m.ordered { m.ordinal } else { 0 },
                checked: m.checked,
                text,
                inlines,
                children: Vec::new(),
            });
        } else {
            break;
        }
    }

    (
        BlockPayload::List {
            ordered,
            start,
            items,
        },
        i,
    )
}

fn try_parse_standalone_media(trimmed: &str) -> Option<BlockPayload> {
    if !trimmed.starts_with("![") || !trimmed.ends_with(')') {
        return None;
    }
    let spans = parse_inlines(trimmed);
    if spans.len() != 1 {
        return None;
    }
    if let crate::ir::InlineSpanIR::InlineImage { src, alt, title, .. } = &spans[0] {
        let lower = src.to_ascii_lowercase();
        let clean = lower.split(['?', '#']).next().unwrap_or(&lower);
        let kind = if clean.ends_with(".mp3")
            || clean.ends_with(".wav")
            || clean.ends_with(".m4a")
            || clean.ends_with(".ogg")
            || clean.ends_with(".flac")
        {
            MediaKind::Audio
        } else if clean.ends_with(".mp4")
            || clean.ends_with(".webm")
            || clean.ends_with(".mov")
            || clean.ends_with(".mkv")
        {
            MediaKind::Video
        } else {
            MediaKind::Image
        };
        return Some(BlockPayload::MediaBlock {
            kind,
            src: src.clone(),
            alt: alt.clone(),
            title: title.clone(),
        });
    }
    None
}

fn slugify_anchor(text: &str) -> String {
    let mut slug = String::with_capacity(text.len());
    let mut prev_dash = false;
    for ch in text.chars() {
        if ch.is_alphanumeric() {
            for lc in ch.to_lowercase() {
                slug.push(lc);
            }
            prev_dash = false;
        } else if (ch.is_whitespace() || ch == '-' || ch == '_') && !prev_dash && !slug.is_empty() {
            slug.push('-');
            prev_dash = true;
        }
    }
    slug.trim_end_matches('-').to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn table_separator_parses_all_gfm_alignments_and_optional_outer_pipes() {
        assert_eq!(
            parse_table_separator("| :--- | ---: | :---: | --- |"),
            Some(vec![
                TableAlignment::Left,
                TableAlignment::Right,
                TableAlignment::Center,
                TableAlignment::None,
            ])
        );
        assert_eq!(
            parse_table_separator(":--- | ---: | :---:"),
            Some(vec![
                TableAlignment::Left,
                TableAlignment::Right,
                TableAlignment::Center,
            ])
        );
        assert_eq!(
            parse_table_separator("| :--- | ---"),
            Some(vec![TableAlignment::Left, TableAlignment::None])
        );
        // Accidental double pipe `||` typo emitted by LLMs must still parse cleanly.
        assert_eq!(
            parse_table_separator("|:---|:---:||---:|"),
            Some(vec![
                TableAlignment::Left,
                TableAlignment::Center,
                TableAlignment::Right,
            ])
        );
        // Non-separator prose with pipes and hyphens must never be misclassified.
        assert_eq!(parse_table_separator("| foo-bar | baz |"), None);
    }

    #[test]
    fn table_cells_preserve_pipes_in_multibacktick_code_and_math_without_breaking_prices() {
        let mut hl = None;
        let doc = "\
| 项 | 表达式 | 价格 |
|:---|:---:||---:|
| 代码 | ``a | b`` | $100 |
| 数学 | $|x| + |y|$ | $200 |
| 转义 | a \\| b | $300 |
## 紧接标题 | 含竖线";
        let blocks = parse_blocks(doc, false, 0, &mut hl);
        assert_eq!(blocks.len(), 2);
        match &blocks[0].payload {
            BlockPayload::TableBlock { col_count, rows, .. } => {
                assert_eq!(*col_count, 3);
                assert_eq!(rows.len(), 3);
                assert_eq!(rows[0][1].text, "``a | b``");
                assert_eq!(rows[0][2].text, "$100");
                assert_eq!(rows[1][1].text, "$|x| + |y|$");
                assert_eq!(rows[1][2].text, "$200");
                assert_eq!(rows[2][1].text, "a | b");
                assert_eq!(rows[2][2].text, "$300");
            }
            other => panic!("expected TableBlock, got {other:?}"),
        }
        assert!(matches!(blocks[1].payload, BlockPayload::Heading { level: 2, .. }));
    }

    #[test]
    fn single_line_math_with_trailing_prose_is_never_truncated() {
        let mut hl = None;
        let blocks = parse_blocks("$$E=mc^2$$ 是爱因斯坦质能方程。\n\n\\[a+b\\] 同理。", false, 0, &mut hl);
        assert_eq!(blocks.len(), 2);
        match &blocks[0].payload {
            BlockPayload::Paragraph { text, inlines } => {
                assert!(text.contains("是爱因斯坦质能方程"));
                assert!(inlines.iter().any(|s| matches!(s, crate::ir::InlineSpanIR::InlineMath { latex, .. } if latex == "E=mc^2")));
            }
            other => panic!("expected Paragraph, got {other:?}"),
        }
        match &blocks[1].payload {
            BlockPayload::Paragraph { text, inlines } => {
                assert!(text.contains("同理"));
                assert!(inlines.iter().any(|s| matches!(s, crate::ir::InlineSpanIR::InlineMath { latex, .. } if latex == "a+b")));
            }
            other => panic!("expected Paragraph, got {other:?}"),
        }
    }
}
