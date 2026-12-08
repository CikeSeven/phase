//! Unified Diff parser with `imara-diff` intra-line word-level highlight offsets.

use crate::ir::{DiffHunkIR, DiffLineIR, DiffLineKind};
use crate::utf16::Utf16Index;
use imara_diff::{Algorithm, Diff, InternedInput, TokenSource};

struct SliceTokens<'a>(&'a [&'a str]);

impl<'a> TokenSource for SliceTokens<'a> {
    type Token = &'a str;
    type Tokenizer = std::iter::Copied<std::slice::Iter<'a, &'a str>>;

    fn tokenize(&self) -> Self::Tokenizer {
        self.0.iter().copied()
    }

    fn estimate_tokens(&self) -> u32 {
        self.0.len() as u32
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ParsedDiff {
    pub file_path: Option<String>,
    pub hunks: Vec<DiffHunkIR>,
    pub additions: u32,
    pub deletions: u32,
}

/// Parses a unified or simplified diff into hunks with exact line numbers and UTF-16 word diffs.
pub fn parse_diff_block(raw: &str) -> ParsedDiff {
    let mut file_path: Option<String> = None;
    let mut hunks: Vec<DiffHunkIR> = Vec::new();
    let mut current_hunk: Option<DiffHunkIR> = None;
    let mut old_ln: Option<u32> = None;
    let mut new_ln: Option<u32> = None;
    let mut additions: u32 = 0;
    let mut deletions: u32 = 0;

    for raw_line in raw.lines() {
        let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        if let Some(rest) = line.strip_prefix("diff --git ") {
            if let Some(b_part) = rest.split_whitespace().last() {
                file_path = Some(b_part.trim_start_matches("b/").to_string());
            }
            continue;
        }
        if let Some(rest) = line.strip_prefix("+++ ") {
            let candidate = rest.split('\t').next().unwrap_or(rest).trim();
            if candidate != "/dev/null" && !candidate.is_empty() {
                file_path = Some(candidate.trim_start_matches("b/").to_string());
            }
            continue;
        }
        if line.starts_with("--- ") || line.starts_with("index ") {
            continue;
        }
        if line.starts_with("@@ ") {
            if let Some(mut h) = current_hunk.take() {
                annotate_word_diffs(&mut h.lines);
                hunks.push(h);
            }
            let (o, n) = parse_hunk_header(line);
            old_ln = o;
            new_ln = n;
            current_hunk = Some(DiffHunkIR {
                header: line.to_string(),
                lines: Vec::new(),
            });
            continue;
        }

        let hunk = current_hunk.get_or_insert_with(|| DiffHunkIR {
            header: String::new(),
            lines: Vec::new(),
        });

        if let Some(body) = line.strip_prefix('+') {
            additions += 1;
            let nl = new_ln;
            if let Some(v) = new_ln.as_mut() {
                *v += 1;
            }
            hunk.lines.push(DiffLineIR {
                kind: DiffLineKind::Added,
                old_line: None,
                new_line: nl,
                text: body.to_string(),
                word_highlights: Vec::new(),
            });
        } else if let Some(body) = line.strip_prefix('-') {
            deletions += 1;
            let ol = old_ln;
            if let Some(v) = old_ln.as_mut() {
                *v += 1;
            }
            hunk.lines.push(DiffLineIR {
                kind: DiffLineKind::Removed,
                old_line: ol,
                new_line: None,
                text: body.to_string(),
                word_highlights: Vec::new(),
            });
        } else {
            let body = line.strip_prefix(' ').unwrap_or(line);
            let ol = old_ln;
            let nl = new_ln;
            if let Some(v) = old_ln.as_mut() {
                *v += 1;
            }
            if let Some(v) = new_ln.as_mut() {
                *v += 1;
            }
            hunk.lines.push(DiffLineIR {
                kind: DiffLineKind::Context,
                old_line: ol,
                new_line: nl,
                text: body.to_string(),
                word_highlights: Vec::new(),
            });
        }
    }

    if let Some(mut h) = current_hunk.take() {
        annotate_word_diffs(&mut h.lines);
        hunks.push(h);
    }

    ParsedDiff {
        file_path,
        hunks,
        additions,
        deletions,
    }
}

fn parse_hunk_header(line: &str) -> (Option<u32>, Option<u32>) {
    // Format: @@ -12,5 +14,7 @@ optional context
    let mut old_start = None;
    let mut new_start = None;
    for part in line.split_whitespace() {
        if let Some(rest) = part.strip_prefix('-') {
            old_start = rest.split(',').next().and_then(|s| s.parse::<u32>().ok());
        } else if let Some(rest) = part.strip_prefix('+') {
            new_start = rest.split(',').next().and_then(|s| s.parse::<u32>().ok());
        }
    }
    (old_start, new_start)
}

/// Computes intra-line word-level UTF-16 highlight pairs for paired removed/added blocks.
fn annotate_word_diffs(lines: &mut [DiffLineIR]) {
    let mut i = 0;
    while i < lines.len() {
        if lines[i].kind != DiffLineKind::Removed {
            i += 1;
            continue;
        }
        let rem_start = i;
        while i < lines.len() && lines[i].kind == DiffLineKind::Removed {
            i += 1;
        }
        let rem_end = i;
        let add_start = i;
        while i < lines.len() && lines[i].kind == DiffLineKind::Added {
            i += 1;
        }
        let add_end = i;
        let rem_len = rem_end - rem_start;
        let add_len = add_end - add_start;
        if rem_len > 0 && rem_len == add_len && rem_len <= 32 {
            for offset in 0..rem_len {
                let (rem_hl, add_hl) = compute_inline_word_diff(
                    &lines[rem_start + offset].text,
                    &lines[add_start + offset].text,
                );
                lines[rem_start + offset].word_highlights = rem_hl;
                lines[add_start + offset].word_highlights = add_hl;
            }
        }
    }
}

/// Computes flat UTF-16 `[start, end, ...]` changed word ranges for two lines using `imara-diff`.
pub fn compute_inline_word_diff(old_line: &str, new_line: &str) -> (Vec<u32>, Vec<u32>) {
    if old_line.len() > 2048 || new_line.len() > 2048 {
        return (Vec::new(), Vec::new());
    }
    let old_tokens = tokenize_words(old_line);
    let new_tokens = tokenize_words(new_line);
    if old_tokens.is_empty() || new_tokens.is_empty() {
        return (Vec::new(), Vec::new());
    }
    let old_slices: Vec<&str> = old_tokens.iter().map(|&(s, e)| &old_line[s..e]).collect();
    let new_slices: Vec<&str> = new_tokens.iter().map(|&(s, e)| &new_line[s..e]).collect();

    let input = InternedInput::new(
        SliceTokens(old_slices.as_slice()),
        SliceTokens(new_slices.as_slice()),
    );
    let mut diff = Diff::compute(Algorithm::Histogram, &input);
    diff.postprocess_lines(&input);

    let old_u16 = Utf16Index::new(old_line);
    let new_u16 = Utf16Index::new(new_line);
    let mut old_hl = Vec::new();
    let mut new_hl = Vec::new();

    for hunk in diff.hunks() {
        if !hunk.before.is_empty() {
            let b_start = old_tokens[hunk.before.start as usize].0;
            let b_end = old_tokens[hunk.before.end as usize - 1].1;
            let s = old_u16.byte_to_u16(b_start);
            let e = old_u16.byte_to_u16(b_end);
            if s < e {
                old_hl.push(s);
                old_hl.push(e);
            }
        }
        if !hunk.after.is_empty() {
            let a_start = new_tokens[hunk.after.start as usize].0;
            let a_end = new_tokens[hunk.after.end as usize - 1].1;
            let s = new_u16.byte_to_u16(a_start);
            let e = new_u16.byte_to_u16(a_end);
            if s < e {
                new_hl.push(s);
                new_hl.push(e);
            }
        }
    }
    (old_hl, new_hl)
}

fn tokenize_words(s: &str) -> Vec<(usize, usize)> {
    let mut out = Vec::new();
    let mut chars = s.char_indices().peekable();
    while let Some((start, ch)) = chars.next() {
        let mut end = start + ch.len_utf8();
        if ch.is_alphanumeric() || ch == '_' {
            while let Some(&(ni, nch)) = chars.peek() {
                if nch.is_alphanumeric() || nch == '_' {
                    end = ni + nch.len_utf8();
                    chars.next();
                } else {
                    break;
                }
            }
        } else if ch.is_whitespace() {
            while let Some(&(ni, nch)) = chars.peek() {
                if nch.is_whitespace() {
                    end = ni + nch.len_utf8();
                    chars.next();
                } else {
                    break;
                }
            }
        }
        out.push((start, end));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_unified_diff_and_inline_word_highlights() {
        let raw = "\
--- a/lib/main.dart
+++ b/lib/main.dart
@@ -10,3 +10,3 @@ void main()
 final a = 1;
-final timeout = 30;
+final timeout = 12;
 runApp();";
        let d = parse_diff_block(raw);
        assert_eq!(d.file_path.as_deref(), Some("lib/main.dart"));
        assert_eq!(d.additions, 1);
        assert_eq!(d.deletions, 1);
        assert_eq!(d.hunks.len(), 1);
        let lines = &d.hunks[0].lines;
        assert_eq!(lines[1].old_line, Some(11));
        assert_eq!(lines[2].new_line, Some(11));
        // "30" and "12" highlighted in UTF-16
        assert!(!lines[1].word_highlights.is_empty());
        assert!(!lines[2].word_highlights.is_empty());
    }
}
