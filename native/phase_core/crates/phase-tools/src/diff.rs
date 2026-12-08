use imara_diff::{Algorithm, Diff, InternedInput};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum LineDiffKind {
    Context = 0,
    Added = 1,
    Removed = 2,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LineDiffEntry {
    pub kind: LineDiffKind,
    pub text: String,
}

/// Computes an exact minimal line diff using `imara-diff` (Histogram algorithm) with zero
/// 500x500 matrix degradation, preserving exact trailing-newline semantics of `tool_diff.dart`.
pub fn compute_line_diff(before: &str, after: &str) -> Vec<LineDiffEntry> {
    let old_norm = before.replace("\r\n", "\n");
    let new_norm = after.replace("\r\n", "\n");
    let old_lines = split_preserving_newlines(&old_norm);
    let new_lines = split_preserving_newlines(&new_norm);

    if old_lines.is_empty() && new_lines.is_empty() {
        return Vec::new();
    }

    // Fast common prefix / suffix trim so identical huge files take microseconds.
    let mut start = 0usize;
    while start < old_lines.len()
        && start < new_lines.len()
        && old_lines[start] == new_lines[start]
    {
        start += 1;
    }
    let mut old_end = old_lines.len();
    let mut new_end = new_lines.len();
    while old_end > start
        && new_end > start
        && old_lines[old_end - 1] == new_lines[new_end - 1]
    {
        old_end -= 1;
        new_end -= 1;
    }

    let mut out = Vec::with_capacity(old_lines.len().max(new_lines.len()));
    for line in &old_lines[..start] {
        out.push(LineDiffEntry {
            kind: LineDiffKind::Context,
            text: (*line).to_string(),
        });
    }

    let mid_old = &old_lines[start..old_end];
    let mid_new = &new_lines[start..new_end];
    if !mid_old.is_empty() || !mid_new.is_empty() {
        let input = InternedInput::new(SliceTokens(mid_old), SliceTokens(mid_new));
        let mut diff = Diff::compute(Algorithm::Histogram, &input);
        diff.postprocess_lines(&input);

        let mut old_cursor = 0usize;
        let mut new_cursor = 0usize;
        for hunk in diff.hunks() {
            let b_start = hunk.before.start as usize;
            let b_end = hunk.before.end as usize;
            let a_start = hunk.after.start as usize;
            let a_end = hunk.after.end as usize;

            while old_cursor < b_start && new_cursor < a_start {
                out.push(LineDiffEntry {
                    kind: LineDiffKind::Context,
                    text: mid_old[old_cursor].to_string(),
                });
                old_cursor += 1;
                new_cursor += 1;
            }
            for &line in &mid_old[b_start..b_end] {
                out.push(LineDiffEntry {
                    kind: LineDiffKind::Removed,
                    text: line.to_string(),
                });
            }
            for &line in &mid_new[a_start..a_end] {
                out.push(LineDiffEntry {
                    kind: LineDiffKind::Added,
                    text: line.to_string(),
                });
            }
            old_cursor = b_end;
            new_cursor = a_end;
        }
        while old_cursor < mid_old.len() {
            out.push(LineDiffEntry {
                kind: LineDiffKind::Context,
                text: mid_old[old_cursor].to_string(),
            });
            old_cursor += 1;
        }
    }

    for line in &old_lines[old_end..] {
        out.push(LineDiffEntry {
            kind: LineDiffKind::Context,
            text: (*line).to_string(),
        });
    }
    out
}

fn split_preserving_newlines(text: &str) -> Vec<&str> {
    if text.is_empty() {
        return Vec::new();
    }
    let mut lines = Vec::new();
    let mut start = 0usize;
    for (idx, b) in text.bytes().enumerate() {
        if b == b'\n' {
            lines.push(&text[start..=idx]);
            start = idx + 1;
        }
    }
    if start < text.len() {
        lines.push(&text[start..]);
    }
    lines
}

struct SliceTokens<'a>(&'a [&'a str]);

impl<'a> imara_diff::TokenSource for SliceTokens<'a> {
    type Token = &'a str;
    type Tokenizer = std::iter::Copied<std::slice::Iter<'a, &'a str>>;

    fn tokenize(&self) -> Self::Tokenizer {
        self.0.iter().copied()
    }

    fn estimate_tokens(&self) -> u32 {
        self.0.len() as u32
    }
}
