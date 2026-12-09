//! Linear O(N) inline Markdown parser with zero regex backtracking and UTF-16 offsets.
//!
//! Handles:
//! - Backslash escapes (`\*`, `\$`, `\\`, etc.)
//! - Inline code (single or multi-backtick)
//! - Inline math (`$...$` with strict Pandoc/KaTeX price-safe boundaries, and `\(...\)`)
//! - Inline images `![alt](src "title")`
//! - Links `[label](url "title")`, `<https://...>`, and bare `https://...`
//! - Citations `[^id]` and `[1]`..`[99]`
//! - Emphasis / strong / strike / mark / underline (`**`, `__`, `*`, `_`, `~~`, `==`, `<u>`)
//! - Streaming unclosed anti-jitter: any unclosed marker falls back cleanly to Plain text.

use crate::ir::{
    InlineSpanIR, STYLE_BOLD, STYLE_ITALIC, STYLE_MARK, STYLE_STRIKE, STYLE_UNDERLINE,
};
use crate::utf16::Utf16Index;

/// Tracks delimiters proven to have no valid closing token before `end`, guaranteeing strict O(N).
#[derive(Default)]
struct DeadDelims {
    backtick: bool,
    dollar: bool,
    double_dollar: bool,
    tilde: bool,
    equal: bool,
    star1: bool,
    star2: bool,
    star3: bool,
    under1: bool,
    under2: bool,
    under3: bool,
    bracket: bool,
    backslash_paren: bool,
    backslash_bracket: bool,
}

/// Parses `text` into flat `InlineSpanIR` elements with exact UTF-16 offsets.
pub fn parse_inlines(text: &str) -> Vec<InlineSpanIR> {
    if text.is_empty() {
        return Vec::new();
    }
    let idx = Utf16Index::new(text);
    let mut out = Vec::new();
    let mut dead = DeadDelims::default();
    parse_range(text, 0, text.len(), 0, &idx, &mut dead, &mut out, 0);
    coalesce_plain(out)
}

#[allow(clippy::too_many_arguments)]
fn parse_range(
    src: &str,
    start: usize,
    end: usize,
    style_flags: u8,
    idx: &Utf16Index<'_>,
    dead: &mut DeadDelims,
    out: &mut Vec<InlineSpanIR>,
    depth: u8,
) {
    if start >= end {
        return;
    }
    if depth > 6 {
        push_text(src, start, end, style_flags, idx, out);
        return;
    }

    let bytes = src.as_bytes();
    let mut i = start;
    let mut plain_start = start;

    while i < end {
        let b = bytes[i];
        match b {
            // Backslash escape: `\$`, `\*`, `\\`, `\(` or `\[` inline math
            b'\\' => {
                // Check `\(...\)` inline math
                if !dead.backslash_paren && i + 1 < end && bytes[i + 1] == b'(' {
                    if let Some(close) = find_backslash_close(src, i + 2, end, b')') {
                        let inner = src[i + 2..close].trim();
                        if !inner.is_empty() {
                            flush_text(src, plain_start, i, style_flags, idx, out);
                            out.push(InlineSpanIR::InlineMath {
                                latex: inner.to_string(),
                                u16_start: idx.byte_to_u16(i),
                                u16_end: idx.byte_to_u16(close + 2),
                            });
                            i = close + 2;
                            plain_start = i;
                            continue;
                        }
                    } else {
                        dead.backslash_paren = true;
                    }
                }
                // Check `\[...\]` math embedded inside a paragraph / list / table cell
                if !dead.backslash_bracket && i + 1 < end && bytes[i + 1] == b'[' {
                    if let Some(close) = find_backslash_close(src, i + 2, end, b']') {
                        let inner = src[i + 2..close].trim();
                        if !inner.is_empty() {
                            flush_text(src, plain_start, i, style_flags, idx, out);
                            out.push(InlineSpanIR::InlineMath {
                                latex: inner.to_string(),
                                u16_start: idx.byte_to_u16(i),
                                u16_end: idx.byte_to_u16(close + 2),
                            });
                            i = close + 2;
                            plain_start = i;
                            continue;
                        }
                    } else {
                        dead.backslash_bracket = true;
                    }
                }
                if i + 1 < end && is_escapable(bytes[i + 1]) {
                    flush_text(src, plain_start, i, style_flags, idx, out);
                    push_text(src, i + 1, i + 2, style_flags, idx, out);
                    i += 2;
                    plain_start = i;
                    continue;
                }
                i += 1;
            }

            // Inline code: `` `...` `` or ```` ``...`` ````
            b'`' => {
                let tick_start = i;
                while i < end && bytes[i] == b'`' {
                    i += 1;
                }
                let tick_len = i - tick_start;
                if !dead.backtick {
                    if let Some((code_end, close_end)) =
                        find_closing_backticks(bytes, i, end, tick_len)
                    {
                        flush_text(src, plain_start, tick_start, style_flags, idx, out);
                        let mut raw_code = &src[i..code_end];
                        if raw_code.len() >= 2
                            && raw_code.starts_with(' ')
                            && raw_code.ends_with(' ')
                            && raw_code.bytes().any(|c| c != b' ')
                        {
                            raw_code = &raw_code[1..raw_code.len() - 1];
                        }
                        out.push(InlineSpanIR::InlineCode {
                            code: raw_code.to_string(),
                            u16_start: idx.byte_to_u16(tick_start),
                            u16_end: idx.byte_to_u16(close_end),
                        });
                        i = close_end;
                        plain_start = i;
                        continue;
                    } else if tick_len == 1 && !bytes[i..end].contains(&b'`') {
                        dead.backtick = true;
                    }
                }
            }

            // Inline math: `$...$` (strict boundary checks so `$100 and $200` is NEVER math)
            // and inline-embedded `$$...$$` inside paragraphs / list items / table cells.
            b'$' => {
                let is_double = i + 1 < end && bytes[i + 1] == b'$';
                if is_double {
                    if !dead.double_dollar {
                        if let Some((math_end, close_end)) =
                            find_inline_double_dollar_math(src, i, end)
                        {
                            let inner = src[i + 2..math_end].trim();
                            flush_text(src, plain_start, i, style_flags, idx, out);
                            out.push(InlineSpanIR::InlineMath {
                                latex: inner.to_string(),
                                u16_start: idx.byte_to_u16(i),
                                u16_end: idx.byte_to_u16(close_end),
                            });
                            i = close_end;
                            plain_start = i;
                            continue;
                        } else {
                            dead.double_dollar = true;
                        }
                    }
                    i += 2;
                } else {
                    if !dead.dollar {
                        if let Some((math_end, close_end)) = find_inline_dollar_math(src, i, end) {
                            let inner = &src[i + 1..math_end];
                            flush_text(src, plain_start, i, style_flags, idx, out);
                            out.push(InlineSpanIR::InlineMath {
                                latex: inner.to_string(),
                                u16_start: idx.byte_to_u16(i),
                                u16_end: idx.byte_to_u16(close_end),
                            });
                            i = close_end;
                            plain_start = i;
                            continue;
                        } else if !bytes[i + 1..end].contains(&b'$') {
                            dead.dollar = true;
                        }
                    }
                    i += 1;
                }
            }

            // Inline image: `![alt](url "title")`
            b'!' if !dead.bracket && i + 1 < end && bytes[i + 1] == b'[' => {
                if let Some((alt, url, title, next_i)) = parse_link_or_image(src, i + 1, end) {
                    flush_text(src, plain_start, i, style_flags, idx, out);
                    out.push(InlineSpanIR::InlineImage {
                        src: url,
                        alt,
                        title,
                        u16_start: idx.byte_to_u16(i),
                        u16_end: idx.byte_to_u16(next_i),
                    });
                    i = next_i;
                    plain_start = i;
                    continue;
                }
                i += 1;
            }

            // Links `[label](url)` OR citations `[^id]` / `[1]`
            b'[' => {
                if !dead.bracket {
                    if i + 2 < end && bytes[i + 1] == b'^' {
                        if let Some((ref_id, close_end)) = parse_footnote_ref(src, i, end) {
                            flush_text(src, plain_start, i, style_flags, idx, out);
                            out.push(InlineSpanIR::Citation {
                                label: ref_id.clone(),
                                ref_id,
                                u16_start: idx.byte_to_u16(i),
                                u16_end: idx.byte_to_u16(close_end),
                            });
                            i = close_end;
                            plain_start = i;
                            continue;
                        }
                    }
                    if let Some((label, url, title, next_i)) = parse_link_or_image(src, i, end) {
                        flush_text(src, plain_start, i, style_flags, idx, out);
                        out.push(InlineSpanIR::Link {
                            label,
                            url,
                            title,
                            style_flags,
                            u16_start: idx.byte_to_u16(i),
                            u16_end: idx.byte_to_u16(next_i),
                        });
                        i = next_i;
                        plain_start = i;
                        continue;
                    }
                    if let Some((num, close_end)) = parse_numeric_citation(src, i, end) {
                        flush_text(src, plain_start, i, style_flags, idx, out);
                        out.push(InlineSpanIR::Citation {
                            ref_id: num.clone(),
                            label: num,
                            u16_start: idx.byte_to_u16(i),
                            u16_end: idx.byte_to_u16(close_end),
                        });
                        i = close_end;
                        plain_start = i;
                        continue;
                    }
                    if !bytes[i + 1..end].contains(&b']') {
                        dead.bracket = true;
                    }
                }
                i += 1;
            }

            // Autolinks `<https://...>` or `<u>...</u>` or `<br>`
            b'<' => {
                if let Some((url, close_end)) = parse_angle_autolink(src, i, end) {
                    flush_text(src, plain_start, i, style_flags, idx, out);
                    out.push(InlineSpanIR::Link {
                        label: url.clone(),
                        url,
                        title: None,
                        style_flags,
                        u16_start: idx.byte_to_u16(i),
                        u16_end: idx.byte_to_u16(close_end),
                    });
                    i = close_end;
                    plain_start = i;
                    continue;
                }
                if let Some((inner_start, inner_end, close_end)) =
                    parse_html_inline_tag(src, i, end, "u")
                {
                    flush_text(src, plain_start, i, style_flags, idx, out);
                    let mut inner_dead = DeadDelims::default();
                    parse_range(
                        src,
                        inner_start,
                        inner_end,
                        style_flags | STYLE_UNDERLINE,
                        idx,
                        &mut inner_dead,
                        out,
                        depth + 1,
                    );
                    i = close_end;
                    plain_start = i;
                    continue;
                }
                if let Some((inner_start, inner_end, close_end)) =
                    parse_html_inline_tag(src, i, end, "mark")
                {
                    flush_text(src, plain_start, i, style_flags, idx, out);
                    let mut inner_dead = DeadDelims::default();
                    parse_range(
                        src,
                        inner_start,
                        inner_end,
                        style_flags | STYLE_MARK,
                        idx,
                        &mut inner_dead,
                        out,
                        depth + 1,
                    );
                    i = close_end;
                    plain_start = i;
                    continue;
                }
                if let Some(br_end) = parse_br_tag(src, i, end) {
                    flush_text(src, plain_start, i, style_flags, idx, out);
                    out.push(InlineSpanIR::Plain {
                        text: "\n".to_string(),
                        u16_start: idx.byte_to_u16(i),
                        u16_end: idx.byte_to_u16(br_end),
                    });
                    i = br_end;
                    plain_start = i;
                    continue;
                }
                i += 1;
            }

            // Bare URL `http://` or `https://`
            b'h' if (src[i..end].starts_with("https://") || src[i..end].starts_with("http://"))
                && (i == start || is_url_boundary(bytes[i - 1])) =>
            {
                let url_end = scan_bare_url(src, i, end);
                if url_end > i + 8 {
                    flush_text(src, plain_start, i, style_flags, idx, out);
                    let url = src[i..url_end].to_string();
                    out.push(InlineSpanIR::Link {
                        label: url.clone(),
                        url,
                        title: None,
                        style_flags,
                        u16_start: idx.byte_to_u16(i),
                        u16_end: idx.byte_to_u16(url_end),
                    });
                    i = url_end;
                    plain_start = i;
                    continue;
                }
                i += 1;
            }

            // Strikethrough `~~...~~`
            b'~' if i + 1 < end && bytes[i + 1] == b'~' => {
                if !dead.tilde {
                    let body_start = i + 2;
                    if let Some(close) = find_double_delim(src, body_start, end, b'~') {
                        flush_text(src, plain_start, i, style_flags, idx, out);
                        let mut inner_dead = DeadDelims::default();
                        parse_range(
                            src,
                            body_start,
                            close,
                            style_flags | STYLE_STRIKE,
                            idx,
                            &mut inner_dead,
                            out,
                            depth + 1,
                        );
                        i = close + 2;
                        plain_start = i;
                        continue;
                    } else if body_start < end && !bytes[body_start].is_ascii_whitespace() {
                        // Only poison when the scanner actually searched to `end` without early whitespace reject.
                        dead.tilde = true;
                    }
                }
                i += 2;
            }

            // Mark highlight `==...==`
            b'=' if i + 1 < end && bytes[i + 1] == b'=' => {
                if !dead.equal {
                    let body_start = i + 2;
                    if let Some(close) = find_double_delim(src, body_start, end, b'=') {
                        flush_text(src, plain_start, i, style_flags, idx, out);
                        let mut inner_dead = DeadDelims::default();
                        parse_range(
                            src,
                            body_start,
                            close,
                            style_flags | STYLE_MARK,
                            idx,
                            &mut inner_dead,
                            out,
                            depth + 1,
                        );
                        i = close + 2;
                        plain_start = i;
                        continue;
                    } else if body_start < end && !bytes[body_start].is_ascii_whitespace() {
                        dead.equal = true;
                    }
                }
                i += 2;
            }

            // Bold+Italic `***`, Bold `**`/`__`, Italic `*`/`_`
            b'*' | b'_' => {
                let delim = b;
                if delim == b'_' && i > start && bytes[i - 1].is_ascii_alphanumeric() {
                    i += 1;
                    continue;
                }
                let run_start = i;
                while i < end && bytes[i] == delim && (i - run_start) < 3 {
                    i += 1;
                }
                let run_len = i - run_start;
                if run_len == 3 {
                    let is_dead = if delim == b'*' { dead.star3 } else { dead.under3 };
                    if !is_dead {
                        if let Some(close) = find_triple_delim(src, i, end, delim) {
                            flush_text(src, plain_start, run_start, style_flags, idx, out);
                            let mut inner_dead = DeadDelims::default();
                            parse_range(
                                src,
                                i,
                                close,
                                style_flags | STYLE_BOLD | STYLE_ITALIC,
                                idx,
                                &mut inner_dead,
                                out,
                                depth + 1,
                            );
                            i = close + 3;
                            plain_start = i;
                            continue;
                        } else if i < end && !bytes[i].is_ascii_whitespace() {
                            if delim == b'*' {
                                dead.star3 = true;
                            } else {
                                dead.under3 = true;
                            }
                        }
                    }
                }
                if run_len >= 2 {
                    let is_dead = if delim == b'*' { dead.star2 } else { dead.under2 };
                    if !is_dead {
                        let body_start = run_start + 2;
                        if let Some(close) = find_double_delim(src, body_start, end, delim) {
                            flush_text(src, plain_start, run_start, style_flags, idx, out);
                            let mut inner_dead = DeadDelims::default();
                            parse_range(
                                src,
                                body_start,
                                close,
                                style_flags | STYLE_BOLD,
                                idx,
                                &mut inner_dead,
                                out,
                                depth + 1,
                            );
                            i = close + 2;
                            plain_start = i;
                            continue;
                        } else if body_start < end && !bytes[body_start].is_ascii_whitespace() {
                            if delim == b'*' {
                                dead.star2 = true;
                            } else {
                                dead.under2 = true;
                            }
                        }
                    }
                }
                if run_len == 1 {
                    let is_dead = if delim == b'*' { dead.star1 } else { dead.under1 };
                    if !is_dead {
                        if let Some(close) = find_single_delim(src, i, end, delim) {
                            flush_text(src, plain_start, run_start, style_flags, idx, out);
                            let mut inner_dead = DeadDelims::default();
                            parse_range(
                                src,
                                i,
                                close,
                                style_flags | STYLE_ITALIC,
                                idx,
                                &mut inner_dead,
                                out,
                                depth + 1,
                            );
                            i = close + 1;
                            plain_start = i;
                            continue;
                        } else if i < end && !bytes[i].is_ascii_whitespace() {
                            if delim == b'*' {
                                dead.star1 = true;
                            } else {
                                dead.under1 = true;
                            }
                        }
                    }
                }
            }

            _ => {
                let ch_len = utf8_char_len(b);
                i = (i + ch_len).min(end);
            }
        }
    }

    flush_text(src, plain_start, end, style_flags, idx, out);
}

#[inline]
fn utf8_char_len(first_byte: u8) -> usize {
    if first_byte < 0x80 {
        1
    } else if first_byte < 0xE0 {
        2
    } else if first_byte < 0xF0 {
        3
    } else {
        4
    }
}

fn flush_text(
    src: &str,
    from: usize,
    to: usize,
    style_flags: u8,
    idx: &Utf16Index<'_>,
    out: &mut Vec<InlineSpanIR>,
) {
    if from < to {
        push_text(src, from, to, style_flags, idx, out);
    }
}

fn push_text(
    src: &str,
    from: usize,
    to: usize,
    style_flags: u8,
    idx: &Utf16Index<'_>,
    out: &mut Vec<InlineSpanIR>,
) {
    let text = src[from..to].to_string();
    let u16_start = idx.byte_to_u16(from);
    let u16_end = idx.byte_to_u16(to);
    if style_flags == 0 {
        out.push(InlineSpanIR::Plain {
            text,
            u16_start,
            u16_end,
        });
    } else {
        out.push(InlineSpanIR::Styled {
            text,
            style_flags,
            u16_start,
            u16_end,
        });
    }
}

fn coalesce_plain(spans: Vec<InlineSpanIR>) -> Vec<InlineSpanIR> {
    let mut out: Vec<InlineSpanIR> = Vec::with_capacity(spans.len());
    for span in spans {
        match (out.last_mut(), span) {
            (
                Some(InlineSpanIR::Plain {
                    text: prev,
                    u16_end: prev_end,
                    ..
                }),
                InlineSpanIR::Plain { text, u16_end, .. },
            ) => {
                prev.push_str(&text);
                *prev_end = u16_end;
            }
            (
                Some(InlineSpanIR::Styled {
                    text: prev,
                    style_flags: pf,
                    u16_end: prev_end,
                    ..
                }),
                InlineSpanIR::Styled {
                    text,
                    style_flags,
                    u16_end,
                    ..
                },
            ) if *pf == style_flags => {
                prev.push_str(&text);
                *prev_end = u16_end;
            }
            (_, other) => out.push(other),
        }
    }
    out
}

fn is_escapable(b: u8) -> bool {
    matches!(
        b,
        b'\\' | b'`' | b'*' | b'_' | b'{' | b'}' | b'[' | b']' | b'(' | b')' | b'#' | b'+' | b'-'
            | b'.' | b'!' | b'$' | b'~' | b'|' | b'<' | b'>' | b'='
    )
}

fn is_url_boundary(prev: u8) -> bool {
    prev.is_ascii_whitespace() || matches!(prev, b'(' | b'[' | b'<' | b'"' | b'\'' | b':' | b',')
}

fn find_closing_backticks(
    bytes: &[u8],
    from: usize,
    end: usize,
    tick_len: usize,
) -> Option<(usize, usize)> {
    let mut i = from;
    while i < end {
        if bytes[i] == b'`' {
            let s = i;
            while i < end && bytes[i] == b'`' {
                i += 1;
            }
            if i - s == tick_len {
                return Some((s, i));
            }
        } else {
            i += 1;
        }
    }
    None
}

fn find_backslash_close(src: &str, from: usize, end: usize, close_ch: u8) -> Option<usize> {
    let bytes = src.as_bytes();
    let mut i = from;
    while i + 1 < end {
        if bytes[i] == b'\\' && bytes[i + 1] == close_ch {
            return Some(i);
        }
        i += 1;
    }
    None
}

/// Strict Pandoc/KaTeX inline `$...$` rules:
/// - Opening `$` cannot be followed by whitespace or `$`.
/// - Closing `$` cannot be preceded by whitespace, cannot be escaped, and cannot be followed by ASCII digit.
/// - Single-line (no `\n\n`), prevents `$100 and $200` false positives.
pub(crate) fn find_inline_dollar_math(src: &str, open_idx: usize, end: usize) -> Option<(usize, usize)> {
    let bytes = src.as_bytes();
    if open_idx + 2 >= end {
        return None;
    }
    let next_b = bytes[open_idx + 1];
    if next_b.is_ascii_whitespace() || next_b == b'$' {
        return None;
    }
    // If preceded by alphanumeric (like `foo$bar`), reject.
    if open_idx > 0 && bytes[open_idx - 1].is_ascii_alphanumeric() {
        return None;
    }
    let mut i = open_idx + 1;
    while i < end {
        let b = bytes[i];
        if b == b'\\' {
            i += 2;
            continue;
        }
        if b == b'\n' {
            return None;
        }
        if b == b'`' {
            // Do not cross inline code spans
            return None;
        }
        if b == b'$' {
            let prev = bytes[i - 1];
            if prev.is_ascii_whitespace() {
                return None;
            }
            if i + 1 < end && bytes[i + 1].is_ascii_digit() {
                return None;
            }
            let inner = &src[open_idx + 1..i];
            if !inner.is_empty() {
                return Some((i, i + 1));
            }
            return None;
        }
        i += 1;
    }
    None
}

/// Matches inline-embedded `$$...$$` inside a paragraph, list item, or table cell.
pub(crate) fn find_inline_double_dollar_math(
    src: &str,
    open_idx: usize,
    end: usize,
) -> Option<(usize, usize)> {
    let bytes = src.as_bytes();
    if open_idx + 4 > end || bytes[open_idx] != b'$' || bytes[open_idx + 1] != b'$' {
        return None;
    }
    let mut i = open_idx + 2;
    while i + 1 < end {
        let b = bytes[i];
        if b == b'\\' {
            i += 2;
            continue;
        }
        if b == b'`' {
            return None;
        }
        if b == b'$' && bytes[i + 1] == b'$' {
            let inner = src[open_idx + 2..i].trim();
            if !inner.is_empty() {
                return Some((i, i + 2));
            }
            return None;
        }
        i += 1;
    }
    None
}

fn parse_footnote_ref(src: &str, open_bracket: usize, end: usize) -> Option<(String, usize)> {
    let bytes = src.as_bytes();
    let mut i = open_bracket + 2;
    if i >= end {
        return None;
    }
    while i < end && bytes[i] != b']' {
        let b = bytes[i];
        if b.is_ascii_whitespace() || b == b'[' || b == b'\n' {
            return None;
        }
        i += 1;
    }
    if i < end && bytes[i] == b']' && i > open_bracket + 2 {
        // Make sure it's not a definition `[^id]:`
        if i + 1 < end && bytes[i + 1] == b':' {
            return None;
        }
        let id = src[open_bracket + 2..i].to_string();
        return Some((id, i + 1));
    }
    None
}

fn parse_numeric_citation(src: &str, open_bracket: usize, end: usize) -> Option<(String, usize)> {
    let bytes = src.as_bytes();
    let mut i = open_bracket + 1;
    if i >= end || !bytes[i].is_ascii_digit() {
        return None;
    }
    while i < end && bytes[i].is_ascii_digit() && (i - open_bracket) <= 4 {
        i += 1;
    }
    if i >= end || bytes[i] != b']' {
        return None;
    }
    // Must not be a markdown link `[1](url)` or reference link `[1][ref]` or definition `[1]:`
    if i + 1 < end && matches!(bytes[i + 1], b'(' | b'[' | b':') {
        return None;
    }
    let num = &src[open_bracket + 1..i];
    if num.is_empty() || num == "0" {
        return None;
    }
    Some((num.to_string(), i + 1))
}

fn parse_link_or_image(
    src: &str,
    open_bracket: usize,
    end: usize,
) -> Option<(String, String, Option<String>, usize)> {
    let bytes = src.as_bytes();
    let mut i = open_bracket + 1;
    let mut bracket_depth = 1i32;
    while i < end && bracket_depth > 0 {
        match bytes[i] {
            b'\\' => i += 2,
            b'[' => {
                bracket_depth += 1;
                i += 1;
            }
            b']' => {
                bracket_depth -= 1;
                if bracket_depth == 0 {
                    break;
                }
                i += 1;
            }
            b'\n' => return None,
            _ => i += 1,
        }
    }
    if bracket_depth != 0 || i + 1 >= end || bytes[i + 1] != b'(' {
        return None;
    }
    let label = src[open_bracket + 1..i].to_string();
    let mut j = i + 2;
    while j < end && bytes[j] == b' ' {
        j += 1;
    }
    // Optional `<url>` angle-bracketed destination
    let url_start = j;
    let (url, after_url) = if j < end && bytes[j] == b'<' {
        j += 1;
        let s = j;
        while j < end && bytes[j] != b'>' && bytes[j] != b'\n' {
            j += 1;
        }
        if j >= end || bytes[j] != b'>' {
            return None;
        }
        (src[s..j].to_string(), j + 1)
    } else {
        let mut paren_depth = 0i32;
        while j < end {
            let b = bytes[j];
            if b == b'\\' && j + 1 < end {
                j += 2;
                continue;
            }
            if b == b'(' {
                paren_depth += 1;
            } else if b == b')' {
                if paren_depth == 0 {
                    break;
                }
                paren_depth -= 1;
            } else if b.is_ascii_whitespace() {
                break;
            }
            j += 1;
        }
        (src[url_start..j].to_string(), j)
    };

    let mut k = after_url;
    while k < end && bytes[k] == b' ' {
        k += 1;
    }
    let mut title = None;
    if k < end && (bytes[k] == b'"' || bytes[k] == b'\'') {
        let q = bytes[k];
        k += 1;
        let ts = k;
        while k < end && bytes[k] != q && bytes[k] != b'\n' {
            if bytes[k] == b'\\' && k + 1 < end {
                k += 2;
                continue;
            }
            k += 1;
        }
        if k >= end || bytes[k] != q {
            return None;
        }
        title = Some(src[ts..k].to_string());
        k += 1;
        while k < end && bytes[k] == b' ' {
            k += 1;
        }
    }
    if k < end && bytes[k] == b')' && !url.is_empty() {
        return Some((label, url, title, k + 1));
    }
    None
}

fn parse_angle_autolink(src: &str, open: usize, end: usize) -> Option<(String, usize)> {
    let rest = &src[open + 1..end];
    if !(rest.starts_with("https://") || rest.starts_with("http://")) {
        return None;
    }
    let close = rest.find('>')?;
    let url = &rest[..close];
    if url.bytes().any(|b| b.is_ascii_whitespace() || b == b'<') {
        return None;
    }
    Some((url.to_string(), open + 1 + close + 1))
}

fn parse_html_inline_tag(
    src: &str,
    open: usize,
    end: usize,
    tag: &str,
) -> Option<(usize, usize, usize)> {
    let open_pat = format!("<{}>", tag);
    let close_pat = format!("</{}>", tag);
    if !src[open..end].starts_with(&open_pat) {
        return None;
    }
    let body_start = open + open_pat.len();
    let rel_close = src[body_start..end].find(&close_pat)?;
    let body_end = body_start + rel_close;
    Some((body_start, body_end, body_end + close_pat.len()))
}

fn parse_br_tag(src: &str, open: usize, end: usize) -> Option<usize> {
    let rest = &src[open..end];
    for pat in ["<br>", "<br/>", "<br />", "<BR>", "<BR/>"] {
        if rest.starts_with(pat) {
            return Some(open + pat.len());
        }
    }
    None
}

fn scan_bare_url(src: &str, start: usize, end: usize) -> usize {
    let bytes = src.as_bytes();
    let mut i = start;
    while i < end {
        let b = bytes[i];
        if b.is_ascii_whitespace() || matches!(b, b'<' | b'>' | b'"' | b'\'') {
            break;
        }
        // Stop on CJK/fullwidth punctuation
        if b >= 0x80 {
            let ch = src[i..end].chars().next().unwrap_or(' ');
            if matches!(
                ch,
                '，' | '。' | '；' | '：' | '！' | '？' | '）' | '】' | '》' | '、' | '”'
            ) {
                break;
            }
            i += ch.len_utf8();
        } else {
            i += 1;
        }
    }
    // Strip trailing sentence punctuation
    while i > start && matches!(bytes[i - 1], b'.' | b',' | b';' | b':' | b'!' | b'?' | b')' | b']') {
        // Keep closing `)` if balanced inside URL (like Wikipedia links)
        if bytes[i - 1] == b')' {
            let opens = src[start..i].bytes().filter(|&c| c == b'(').count();
            let closes = src[start..i].bytes().filter(|&c| c == b')').count();
            if closes <= opens {
                break;
            }
        }
        i -= 1;
    }
    i
}

fn find_triple_delim(src: &str, from: usize, end: usize, delim: u8) -> Option<usize> {
    let bytes = src.as_bytes();
    if from >= end || bytes[from].is_ascii_whitespace() {
        return None;
    }
    let mut i = from;
    while i + 2 < end {
        if bytes[i] == b'\\' {
            i += 2;
            continue;
        }
        if bytes[i] == b'`' {
            let s = i;
            while i < end && bytes[i] == b'`' {
                i += 1;
            }
            if let Some((_, ce)) = find_closing_backticks(bytes, i, end, i - s) {
                i = ce;
                continue;
            }
            continue;
        }
        if bytes[i] == delim && bytes[i + 1] == delim && bytes[i + 2] == delim {
            if i > from && !bytes[i - 1].is_ascii_whitespace() {
                return Some(i);
            }
        }
        i += 1;
    }
    None
}

fn find_double_delim(src: &str, from: usize, end: usize, delim: u8) -> Option<usize> {
    let bytes = src.as_bytes();
    if from >= end || bytes[from].is_ascii_whitespace() {
        return None;
    }
    let mut i = from;
    while i + 1 < end {
        if bytes[i] == b'\\' {
            i += 2;
            continue;
        }
        if bytes[i] == b'`' {
            let s = i;
            while i < end && bytes[i] == b'`' {
                i += 1;
            }
            if let Some((_, ce)) = find_closing_backticks(bytes, i, end, i - s) {
                i = ce;
                continue;
            }
            continue;
        }
        if bytes[i] == delim && bytes[i + 1] == delim {
            if i > from && !bytes[i - 1].is_ascii_whitespace() {
                if delim == b'_' && i + 2 < end && bytes[i + 2].is_ascii_alphanumeric() {
                    i += 2;
                    continue;
                }
                return Some(i);
            }
        }
        i += 1;
    }
    None
}

fn find_single_delim(src: &str, from: usize, end: usize, delim: u8) -> Option<usize> {
    let bytes = src.as_bytes();
    if from >= end || bytes[from].is_ascii_whitespace() {
        return None;
    }
    let mut i = from;
    while i < end {
        if bytes[i] == b'\\' {
            i += 2;
            continue;
        }
        if bytes[i] == b'`' {
            let s = i;
            while i < end && bytes[i] == b'`' {
                i += 1;
            }
            if let Some((_, ce)) = find_closing_backticks(bytes, i, end, i - s) {
                i = ce;
                continue;
            }
            continue;
        }
        if bytes[i] == delim {
            // Skip double delimiter inside single emphasis
            if i + 1 < end && bytes[i + 1] == delim {
                i += 2;
                continue;
            }
            if i > from && !bytes[i - 1].is_ascii_whitespace() {
                if delim == b'_' && i + 1 < end && bytes[i + 1].is_ascii_alphanumeric() {
                    i += 1;
                    continue;
                }
                return Some(i);
            }
        }
        i += 1;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_price_safely_without_math_false_positive() {
        let spans = parse_inlines("价格是 $100 和 $200，但公式 $E = mc^2$ 正常解析。");
        assert!(spans.iter().any(|s| matches!(s, InlineSpanIR::InlineMath { latex, .. } if latex == "E = mc^2")));
        let plain: String = spans
            .iter()
            .filter_map(|s| match s {
                InlineSpanIR::Plain { text, .. } => Some(text.as_str()),
                _ => None,
            })
            .collect();
        assert!(plain.contains("$100"));
        assert!(plain.contains("$200"));
    }

    #[test]
    fn handles_unclosed_streaming_delimiters_and_citations() {
        let spans = parse_inlines("参考资料[^src1] 与 [2] 以及未闭合 **粗体");
        assert!(spans.iter().any(|s| matches!(s, InlineSpanIR::Citation { ref_id, .. } if ref_id == "src1")));
        assert!(spans.iter().any(|s| matches!(s, InlineSpanIR::Citation { ref_id, .. } if ref_id == "2")));
        assert!(spans.iter().any(|s| matches!(s, InlineSpanIR::Plain { text, .. } if text.contains("**粗体"))));
    }

    #[test]
    fn adversarial_repeated_markers_stay_linear() {
        let bad = "*".repeat(50_000)
            + &"[".repeat(50_000)
            + &"$$ ".repeat(10_000)
            + &"\\[ ".repeat(10_000)
            + &"== ".repeat(10_000);
        let t0 = std::time::Instant::now();
        let _ = parse_inlines(&bad);
        assert!(t0.elapsed().as_millis() < 250, "inline parser took {:?}", t0.elapsed());
    }

    #[test]
    fn operators_with_spaces_never_poison_subsequent_emphasis_or_mark() {
        let spans = parse_inlines(
            "2 * 3 = 6，后面 *斜体* 生效；x == y 时，==高亮== 生效；** 空格不加粗，但 **真正加粗** 生效。",
        );
        assert!(spans.iter().any(|s| matches!(
            s,
            InlineSpanIR::Styled { text, style_flags, .. }
            if text == "斜体" && (*style_flags & STYLE_ITALIC) != 0
        )));
        assert!(spans.iter().any(|s| matches!(
            s,
            InlineSpanIR::Styled { text, style_flags, .. }
            if text == "高亮" && (*style_flags & STYLE_MARK) != 0
        )));
        assert!(spans.iter().any(|s| matches!(
            s,
            InlineSpanIR::Styled { text, style_flags, .. }
            if text == "真正加粗" && (*style_flags & STYLE_BOLD) != 0
        )));
    }

    #[test]
    fn parses_inline_double_dollar_and_backslash_bracket_math() {
        let spans = parse_inlines(r"根据 $$E = mc^2$$ 以及 \[a^2 + b^2 = c^2\] 推导。");
        let maths: Vec<&str> = spans
            .iter()
            .filter_map(|s| match s {
                InlineSpanIR::InlineMath { latex, .. } => Some(latex.as_str()),
                _ => None,
            })
            .collect();
        assert_eq!(maths, vec!["E = mc^2", "a^2 + b^2 = c^2"]);
    }
}
