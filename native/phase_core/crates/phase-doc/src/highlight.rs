//! `tree-sitter` 20-language incremental syntax highlighter + fast generic lexer fallback.
//!
//! Emits flat UTF-16 triples `[u16_start, u16_end, slot_id, ...]` directly aligned with
//! `QiaoyueSyntaxPalette`:
//!   0 = plain
//!   1 = keyword     (黛蓝, w600)
//!   2 = function    (藤紫)
//!   3 = type        (青碧)
//!   4 = string      (竹青)
//!   5 = number      (琥珀)
//!   6 = command     (缃金, w600)
//!   7 = meta        (檀褐)
//!   8 = comment     (苍灰, italic)
//!   9 = punctuation (次要标点)
//!  10 = addition    (苔, diff +)
//!  11 = deletion    (赭, diff -)

use crate::utf16::Utf16Cursor;
use lru::LruCache;
use std::num::NonZeroUsize;
use std::sync::{Mutex, OnceLock};
use tree_sitter::{InputEdit, Language, Parser, Point, Query, QueryCursor, StreamingIterator, Tree};

pub const SLOT_PLAIN: u32 = 0;
pub const SLOT_KEYWORD: u32 = 1;
pub const SLOT_FUNCTION: u32 = 2;
pub const SLOT_TYPE: u32 = 3;
pub const SLOT_STRING: u32 = 4;
pub const SLOT_NUMBER: u32 = 5;
pub const SLOT_COMMAND: u32 = 6;
pub const SLOT_META: u32 = 7;
pub const SLOT_COMMENT: u32 = 8;
pub const SLOT_PUNCTUATION: u32 = 9;
pub const SLOT_ADDITION: u32 = 10;
pub const SLOT_DELETION: u32 = 11;

/// Safety cap for full single-shot highlighting (256 KiB). Streaming incremental
/// highlighting handles larger files via tail-range queries.
const MAX_FULL_HIGHLIGHT_BYTES: usize = 256 * 1024;
const HIGHLIGHT_CACHE_CAPACITY: usize = 512;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum TsLang {
    Rust,
    Dart,
    Python,
    TypeScript,
    Tsx,
    JavaScript,
    Json,
    Yaml,
    Toml,
    Bash,
    C,
    Cpp,
    Go,
    Java,
    Kotlin,
    Html,
    Css,
    Markdown,
}

impl TsLang {
    pub const ALL: [TsLang; 18] = [
        TsLang::Rust,
        TsLang::Dart,
        TsLang::Python,
        TsLang::TypeScript,
        TsLang::Tsx,
        TsLang::JavaScript,
        TsLang::Json,
        TsLang::Yaml,
        TsLang::Toml,
        TsLang::Bash,
        TsLang::C,
        TsLang::Cpp,
        TsLang::Go,
        TsLang::Java,
        TsLang::Kotlin,
        TsLang::Html,
        TsLang::Css,
        TsLang::Markdown,
    ];

    pub fn canonical_name(self) -> &'static str {
        match self {
            TsLang::Rust => "rust",
            TsLang::Dart => "dart",
            TsLang::Python => "python",
            TsLang::TypeScript => "typescript",
            TsLang::Tsx => "tsx",
            TsLang::JavaScript => "javascript",
            TsLang::Json => "json",
            TsLang::Yaml => "yaml",
            TsLang::Toml => "toml",
            TsLang::Bash => "bash",
            TsLang::C => "c",
            TsLang::Cpp => "cpp",
            TsLang::Go => "go",
            TsLang::Java => "java",
            TsLang::Kotlin => "kotlin",
            TsLang::Html => "html",
            TsLang::Css => "css",
            TsLang::Markdown => "markdown",
        }
    }
}

struct CompiledLang {
    language: Language,
    query: Query,
    /// Precomputed capture_index -> Qiaoyue slot_id (0..=11) for O(1) lookup.
    capture_slots: Vec<u32>,
}

const KOTLIN_HIGHLIGHTS_QUERY: &str = r#"
(line_comment) @comment
(block_comment) @comment
(string_literal) @string
(multiline_string_literal) @string
(character_literal) @string
(number_literal) @number
(float_literal) @number
(annotation) @attribute
(user_type (identifier) @type)
(class_declaration (identifier) @type)
(object_declaration (identifier) @type)
(function_declaration (identifier) @function)
(call_expression (identifier) @function)
[
  "package" "import" "class" "interface" "object" "fun" "val" "var"
  "if" "else" "when" "for" "while" "do" "return"
  "try" "catch" "finally" "throw" "in" "is" "as" "this" "super"
  "public" "private" "protected" "internal" "open" "abstract" "final"
  "override" "data" "sealed" "enum" "companion" "suspend" "inline"
  "lateinit" "const" "operator" "infix" "tailrec" "external"
] @keyword
"#;

fn map_capture_name_to_slot(name: &str, lang: TsLang) -> u32 {
    let head = name.split('.').next().unwrap_or(name);
    match head {
        "comment" => SLOT_COMMENT,
        "keyword" | "conditional" | "repeat" | "include" | "exception" | "storageclass" => {
            SLOT_KEYWORD
        }
        "function" | "method" | "constructor" => {
            if lang == TsLang::Bash && name == "function.call" {
                SLOT_COMMAND
            } else {
                SLOT_FUNCTION
            }
        }
        "type" | "property" | "field" | "tag" | "namespace" | "module" => SLOT_TYPE,
        "string" | "character" | "escape" | "regexp" | "text" => {
            if name.starts_with("text.title") {
                SLOT_KEYWORD
            } else if name.starts_with("text.literal") {
                SLOT_STRING
            } else if name.starts_with("text.uri") || name.starts_with("text.reference") {
                SLOT_TYPE
            } else if name.starts_with("text.emphasis") || name.starts_with("text.strong") {
                SLOT_FUNCTION
            } else {
                SLOT_STRING
            }
        }
        "number" | "float" | "boolean" | "constant" => {
            if name == "constant.builtin" {
                SLOT_NUMBER
            } else {
                SLOT_NUMBER
            }
        }
        "attribute" | "preproc" | "label" | "embedded" => SLOT_META,
        "operator" => {
            if lang == TsLang::Bash {
                SLOT_KEYWORD
            } else {
                SLOT_PUNCTUATION
            }
        }
        "punctuation" => {
            if name == "punctuation.special" {
                SLOT_META
            } else {
                SLOT_PUNCTUATION
            }
        }
        "variable" => {
            if name == "variable.builtin" || name == "variable.parameter" {
                SLOT_FUNCTION
            } else if lang == TsLang::Bash {
                SLOT_FUNCTION
            } else {
                SLOT_PLAIN
            }
        }
        _ => SLOT_PLAIN,
    }
}

fn compile_lang(lang: TsLang) -> CompiledLang {
    let (language, raw_query): (Language, String) = match lang {
        TsLang::Rust => (
            tree_sitter_rust::LANGUAGE.into(),
            tree_sitter_rust::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Dart => (
            tree_sitter_dart_orchard::LANGUAGE.into(),
            tree_sitter_dart_orchard::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Python => (
            tree_sitter_python::LANGUAGE.into(),
            tree_sitter_python::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::TypeScript => (
            tree_sitter_typescript::LANGUAGE_TYPESCRIPT.into(),
            format!(
                "{}\n{}",
                tree_sitter_javascript::HIGHLIGHT_QUERY,
                tree_sitter_typescript::HIGHLIGHTS_QUERY
            ),
        ),
        TsLang::Tsx => (
            tree_sitter_typescript::LANGUAGE_TSX.into(),
            format!(
                "{}\n{}\n{}",
                tree_sitter_javascript::HIGHLIGHT_QUERY,
                tree_sitter_javascript::JSX_HIGHLIGHT_QUERY,
                tree_sitter_typescript::HIGHLIGHTS_QUERY
            ),
        ),
        TsLang::JavaScript => (
            tree_sitter_javascript::LANGUAGE.into(),
            format!(
                "{}\n{}",
                tree_sitter_javascript::HIGHLIGHT_QUERY,
                tree_sitter_javascript::JSX_HIGHLIGHT_QUERY
            ),
        ),
        TsLang::Json => (
            tree_sitter_json::LANGUAGE.into(),
            tree_sitter_json::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Yaml => (
            tree_sitter_yaml::LANGUAGE.into(),
            tree_sitter_yaml::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Toml => (
            tree_sitter_toml_ng::LANGUAGE.into(),
            tree_sitter_toml_ng::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Bash => (
            tree_sitter_bash::LANGUAGE.into(),
            tree_sitter_bash::HIGHLIGHT_QUERY.to_string(),
        ),
        TsLang::C => (
            tree_sitter_c::LANGUAGE.into(),
            tree_sitter_c::HIGHLIGHT_QUERY.to_string(),
        ),
        TsLang::Cpp => (
            tree_sitter_cpp::LANGUAGE.into(),
            format!(
                "{}\n{}",
                tree_sitter_c::HIGHLIGHT_QUERY,
                tree_sitter_cpp::HIGHLIGHT_QUERY
            ),
        ),
        TsLang::Go => (
            tree_sitter_go::LANGUAGE.into(),
            tree_sitter_go::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Java => (
            tree_sitter_java::LANGUAGE.into(),
            tree_sitter_java::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Kotlin => (
            tree_sitter_kotlin_ng::LANGUAGE.into(),
            KOTLIN_HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Html => (
            tree_sitter_html::LANGUAGE.into(),
            tree_sitter_html::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Css => (
            tree_sitter_css::LANGUAGE.into(),
            tree_sitter_css::HIGHLIGHTS_QUERY.to_string(),
        ),
        TsLang::Markdown => (
            tree_sitter_md::LANGUAGE.into(),
            tree_sitter_md::HIGHLIGHT_QUERY_BLOCK.to_string(),
        ),
    };

    let query = match Query::new(&language, &raw_query) {
        Ok(q) => q,
        Err(_) => {
            // Fallback minimal safe query if any upstream query pattern ever mismatches.
            Query::new(&language, "").expect("empty query always valid")
        }
    };

    let capture_slots = query
        .capture_names()
        .iter()
        .map(|n| map_capture_name_to_slot(n, lang))
        .collect();

    CompiledLang {
        language,
        query,
        capture_slots,
    }
}

fn get_compiled(lang: TsLang) -> &'static CompiledLang {
    static LANGS: [OnceLock<CompiledLang>; 18] = [const { OnceLock::new() }; 18];
    LANGS[lang as usize].get_or_init(|| compile_lang(lang))
}

/// Checks if a language tag represents explicitly plain/unhighlighted output.
pub fn is_plain_language(lang: &str) -> bool {
    matches!(
        lang.trim().to_ascii_lowercase().as_str(),
        "plain"
            | "plaintext"
            | "text"
            | "txt"
            | "log"
            | "logs"
            | "csv"
            | "tsv"
            | "output"
            | "stdout"
            | "stderr"
            | "none"
            | "raw"
    )
}

/// Resolves language tag or alias to a Tier-1 `TsLang` if supported.
pub fn resolve_ts_language(raw: Option<&str>) -> Option<TsLang> {
    let tag = raw?.trim().to_ascii_lowercase();
    let head = tag.split_whitespace().next().unwrap_or("");
    match head {
        "rs" | "rust" => Some(TsLang::Rust),
        "dart" => Some(TsLang::Dart),
        "py" | "py3" | "python" | "python3" => Some(TsLang::Python),
        "ts" | "typescript" => Some(TsLang::TypeScript),
        "tsx" => Some(TsLang::Tsx),
        "js" | "jsx" | "mjs" | "cjs" | "javascript" => Some(TsLang::JavaScript),
        "json" | "jsonc" | "jsonl" | "ndjson" => Some(TsLang::Json),
        "yml" | "yaml" => Some(TsLang::Yaml),
        "toml" => Some(TsLang::Toml),
        "sh" | "bash" | "zsh" | "shell" | "console" | "shellsession" => Some(TsLang::Bash),
        "c" | "h" => Some(TsLang::C),
        "cpp" | "cc" | "cxx" | "hpp" | "hh" | "hxx" | "c++" => Some(TsLang::Cpp),
        "go" | "golang" => Some(TsLang::Go),
        "java" => Some(TsLang::Java),
        "kt" | "kts" | "kotlin" => Some(TsLang::Kotlin),
        "html" | "htm" | "xhtml" | "xml" | "svg" | "plist" => Some(TsLang::Html),
        "css" | "scss" | "less" => Some(TsLang::Css),
        "md" | "markdown" | "mdx" => Some(TsLang::Markdown),
        _ => None,
    }
}

/// Infers canonical language name from a file path (100% compatible with `ChatCodeHighlighter.languageForPath`).
pub fn language_for_path(path: &str) -> Option<&'static str> {
    let trimmed = path.trim();
    if trimmed.is_empty() {
        return None;
    }
    let normalized = trimmed.replace('\\', "/");
    let base = normalized.rsplit('/').next().unwrap_or("").to_ascii_lowercase();
    match base.as_str() {
        "dockerfile" => return Some("dockerfile"),
        "makefile" | "gnumakefile" => return Some("makefile"),
        ".bashrc" | ".zshrc" | ".profile" => return Some("bash"),
        _ => {}
    }
    if base.starts_with("dockerfile.") {
        return Some("dockerfile");
    }
    if base == ".env" || base.starts_with(".env.") {
        return Some("bash");
    }
    let dot = base.rfind('.')?;
    let ext = &base[dot + 1..];
    match ext {
        "dart" => Some("dart"),
        "kt" | "kts" => Some("kotlin"),
        "java" => Some("java"),
        "rs" => Some("rust"),
        "py" | "pyi" => Some("python"),
        "js" | "mjs" | "cjs" | "jsx" => Some("javascript"),
        "ts" => Some("typescript"),
        "tsx" => Some("tsx"),
        "json" | "arb" | "jsonc" => Some("json"),
        "yaml" | "yml" => Some("yaml"),
        "toml" => Some("toml"),
        "md" | "markdown" => Some("markdown"),
        "sh" | "bash" | "zsh" => Some("bash"),
        "ps1" => Some("powershell"),
        "c" | "h" => Some("c"),
        "cc" | "cpp" | "cxx" | "hpp" | "hh" => Some("cpp"),
        "cs" => Some("csharp"),
        "go" => Some("go"),
        "swift" => Some("swift"),
        "rb" => Some("ruby"),
        "php" => Some("php"),
        "lua" => Some("lua"),
        "sql" => Some("sql"),
        "html" | "htm" | "xml" | "svg" | "plist" | "gradle" => {
            if ext == "gradle" {
                Some("kotlin")
            } else {
                Some("html")
            }
        }
        "css" | "scss" | "less" => Some("css"),
        "diff" | "patch" => Some("diff"),
        "ini" | "cfg" | "conf" | "properties" | "env" => Some("ini"),
        _ => None,
    }
}

/// O(1) prefix heuristic when no explicit language tag is provided.
pub fn guess_language(code: &str) -> Option<&'static str> {
    let trimmed = code.trim_start();
    if trimmed.is_empty() {
        return None;
    }
    let first_line = trimmed.lines().next().unwrap_or("");
    if first_line.starts_with("#!") {
        if first_line.contains("python") {
            return Some("python");
        }
        if first_line.contains("node") {
            return Some("javascript");
        }
        return Some("bash");
    }
    if trimmed.starts_with("diff --git ")
        || (trimmed.starts_with("--- ") && trimmed.contains("\n+++ "))
        || trimmed.starts_with("@@ -")
    {
        return Some("diff");
    }
    if (trimmed.starts_with('{') && trimmed.trim_end().ends_with('}'))
        || (trimmed.starts_with('[') && trimmed.trim_end().ends_with(']'))
    {
        if trimmed.contains("\":") || trimmed.contains("\" :") {
            return Some("json");
        }
    }
    if trimmed.starts_with("<!DOCTYPE") || trimmed.starts_with("<html") || trimmed.starts_with("<svg") || trimmed.starts_with("<?xml") {
        return Some("html");
    }
    if first_line.starts_with("FROM ") && trimmed.contains("\nRUN ") {
        return Some("dockerfile");
    }
    if first_line.starts_with("import 'package:") || first_line.starts_with("import \"package:") {
        return Some("dart");
    }
    if first_line.starts_with("package main") || trimmed.contains("\nfunc main()") {
        return Some("go");
    }
    if first_line.starts_with("fn main()") || trimmed.contains("pub fn ") || trimmed.contains("use std::") {
        return Some("rust");
    }
    if first_line.starts_with("def ") || first_line.starts_with("from ") && first_line.contains(" import ") {
        return Some("python");
    }
    let upper = first_line.to_ascii_uppercase();
    if upper.starts_with("SELECT ")
        || upper.starts_with("INSERT INTO ")
        || upper.starts_with("CREATE TABLE ")
        || upper.starts_with("UPDATE ")
    {
        return Some("sql");
    }
    None
}

/// Extracts non-overlapping sorted UTF-16 triples `[u16_start, u16_end, slot, ...]` from a Tree range.
fn collect_query_highlights(
    compiled: &CompiledLang,
    tree: &Tree,
    code: &str,
    byte_range: std::ops::Range<usize>,
) -> Vec<u32> {
    let mut cursor = QueryCursor::new();
    cursor.set_byte_range(byte_range);
    let mut raw_spans: Vec<(usize, usize, u32)> = Vec::new();
    let bytes = code.as_bytes();
    let mut captures = cursor.captures(&compiled.query, tree.root_node(), bytes);
    while let Some((m, cap_idx)) = captures.next() {
        let cap = m.captures[*cap_idx];
        let slot = compiled
            .capture_slots
            .get(cap.index as usize)
            .copied()
            .unwrap_or(SLOT_PLAIN);
        if slot == SLOT_PLAIN {
            continue;
        }
        let range = cap.node.byte_range();
        if range.start < range.end && range.end <= code.len() {
            raw_spans.push((range.start, range.end, slot));
        }
    }
    normalize_byte_spans_to_u16(code, raw_spans)
}

/// Converts sorted/overlapping `(byte_start, byte_end, slot)` into strictly non-overlapping UTF-16 triples.
/// More specific (smaller/later) spans win inside overlapping parent spans, and adjacent same-slot spans merge.
fn normalize_byte_spans_to_u16(code: &str, mut spans: Vec<(usize, usize, u32)>) -> Vec<u32> {
    if spans.is_empty() {
        return Vec::new();
    }
    // Sort by start ascending, then shorter (more specific) span first.
    spans.sort_unstable_by(|a, b| a.0.cmp(&b.0).then_with(|| (a.1 - a.0).cmp(&(b.1 - b.0))));

    let mut out = Vec::with_capacity(spans.len() * 3);
    let mut u16_cursor = Utf16Cursor::new(code);
    let mut last_byte_end: usize = 0;

    for (s, e, slot) in spans {
        if slot == SLOT_PLAIN || s >= e {
            continue;
        }
        let start = s.max(last_byte_end);
        if start >= e {
            continue;
        }
        let u16_s = u16_cursor.advance_to(start);
        let u16_e = u16_cursor.advance_to(e);
        if u16_s < u16_e {
            // Merge contiguous identical slots to shrink FFI payload & Dart TextSpan count.
            let len = out.len();
            if len >= 3 && out[len - 2] == u16_s && out[len - 1] == slot {
                out[len - 2] = u16_e;
            } else {
                out.push(u16_s);
                out.push(u16_e);
                out.push(slot);
            }
            last_byte_end = e;
        }
    }
    out
}

/// Stateful incremental highlighter reused across streaming chunks of an active code block.
pub struct IncrementalHighlighter {
    lang: TsLang,
    parser: Parser,
    tree: Option<Tree>,
    prev_code: String,
    prev_highlights: Vec<u32>,
}

impl IncrementalHighlighter {
    pub fn new(lang: TsLang) -> Option<Self> {
        let compiled = get_compiled(lang);
        let mut parser = Parser::new();
        parser.set_language(&compiled.language).ok()?;
        Some(Self {
            lang,
            parser,
            tree: None,
            prev_code: String::new(),
            prev_highlights: Vec::new(),
        })
    }

    pub fn lang(&self) -> TsLang {
        self.lang
    }

    /// Incrementally updates parse tree and re-highlights ONLY the modified tail region!
    pub fn update(&mut self, new_code: &str) -> Vec<u32> {
        if new_code.is_empty() {
            self.tree = None;
            self.prev_code.clear();
            self.prev_highlights.clear();
            return Vec::new();
        }
        if new_code == self.prev_code && !self.prev_highlights.is_empty() {
            return self.prev_highlights.clone();
        }

        let compiled = get_compiled(self.lang);
        let common_prefix = longest_common_char_prefix(&self.prev_code, new_code);

        // Incremental edit when previous tree exists and a prefix is preserved.
        if let Some(mut old_tree) = self.tree.take() {
            if common_prefix > 0 {
                let start_point = point_at(&self.prev_code, common_prefix);
                let old_end_point = point_at(&self.prev_code, self.prev_code.len());
                let new_end_point = point_at(new_code, new_code.len());
                let edit = InputEdit {
                    start_byte: common_prefix,
                    old_end_byte: self.prev_code.len(),
                    new_end_byte: new_code.len(),
                    start_position: start_point,
                    old_end_position: old_end_point,
                    new_end_position: new_end_point,
                };
                old_tree.edit(&edit);
                if let Some(new_tree) = self.parser.parse(new_code, Some(&old_tree)) {
                    // Intersect AST changed ranges with edit boundary so retroactive syntax repairs
                    // (like a closing `}` fixing an outer `function_item`) re-highlight accurately.
                    let min_changed = old_tree
                        .changed_ranges(&new_tree)
                        .map(|r| r.start_byte)
                        .min()
                        .unwrap_or(common_prefix)
                        .min(common_prefix);
                    let rehl_byte = rollback_lines(new_code, min_changed, 1);
                    let rehl_u16 = crate::utf16::str_u16_len(&new_code[..rehl_byte]);
                    // Keep cached highlights strictly before `rehl_u16`.
                    let mut kept = Vec::with_capacity(self.prev_highlights.len() + 64);
                    let mut idx = 0;
                    while idx + 2 < self.prev_highlights.len() {
                        let s = self.prev_highlights[idx];
                        let e = self.prev_highlights[idx + 1];
                        let sl = self.prev_highlights[idx + 2];
                        if e <= rehl_u16 {
                            kept.push(s);
                            kept.push(e);
                            kept.push(sl);
                        } else {
                            break;
                        }
                        idx += 3;
                    }
                    // Query ONLY the tail byte range!
                    let tail = collect_query_highlights(
                        compiled,
                        &new_tree,
                        new_code,
                        rehl_byte..new_code.len(),
                    );
                    let mut t_idx = 0;
                    while t_idx + 2 < tail.len() {
                        let s = tail[t_idx];
                        let e = tail[t_idx + 1];
                        let sl = tail[t_idx + 2];
                        if s >= rehl_u16 {
                            let len = kept.len();
                            if len >= 3 && kept[len - 2] == s && kept[len - 1] == sl {
                                kept[len - 2] = e;
                            } else {
                                kept.push(s);
                                kept.push(e);
                                kept.push(sl);
                            }
                        }
                        t_idx += 3;
                    }
                    self.tree = Some(new_tree);
                    self.prev_code.clear();
                    self.prev_code.push_str(new_code);
                    self.prev_highlights = kept.clone();
                    return kept;
                }
            }
        }

        // Fresh parse.
        let highlights = if let Some(new_tree) = self.parser.parse(new_code, None) {
            let hl = collect_query_highlights(compiled, &new_tree, new_code, 0..new_code.len());
            self.tree = Some(new_tree);
            hl
        } else {
            Vec::new()
        };
        self.prev_code.clear();
        self.prev_code.push_str(new_code);
        self.prev_highlights = highlights.clone();
        highlights
    }
}

fn longest_common_char_prefix(a: &str, b: &str) -> usize {
    let ab = a.as_bytes();
    let bb = b.as_bytes();
    let min_len = ab.len().min(bb.len());
    let mut i = 0;
    while i < min_len && ab[i] == bb[i] {
        i += 1;
    }
    // Step back to valid UTF-8 char boundary.
    while i > 0 && (!a.is_char_boundary(i) || !b.is_char_boundary(i)) {
        i -= 1;
    }
    i
}

fn rollback_lines(text: &str, byte_pos: usize, lines_back: usize) -> usize {
    let mut pos = byte_pos.min(text.len());
    let mut remaining = lines_back;
    while pos > 0 {
        if text.as_bytes()[pos - 1] == b'\n' {
            if remaining == 0 {
                return pos;
            }
            remaining -= 1;
        }
        pos -= 1;
    }
    0
}

fn point_at(text: &str, byte_offset: usize) -> Point {
    let prefix = &text[..byte_offset.min(text.len())];
    let mut row = 0usize;
    let mut last_nl = 0usize;
    for (i, b) in prefix.bytes().enumerate() {
        if b == b'\n' {
            row += 1;
            last_nl = i + 1;
        }
    }
    Point {
        row,
        column: prefix.len() - last_nl,
    }
}

/// Fast zero-bloat fallback lexer for diff, Dockerfile, INI, Lua, PHP, Ruby, C#, PowerShell, etc.
fn highlight_fallback(lang: &str, code: &str) -> Vec<u32> {
    let lower = lang.trim().to_ascii_lowercase();
    if lower == "diff" || lower == "patch" {
        return highlight_diff_lines(code);
    }
    let is_sql = matches!(
        lower.as_str(),
        "sql" | "pgsql" | "postgres" | "postgresql" | "sqlite" | "mysql"
    );
    let is_swift = lower == "swift";
    let bytes = code.as_bytes();
    let len = bytes.len();
    let mut spans: Vec<(usize, usize, u32)> = Vec::new();
    let mut i = 0usize;

    while i < len {
        let b = bytes[i];
        // Line comments: //, #, --
        if (b == b'/' && i + 1 < len && bytes[i + 1] == b'/')
            || (!is_sql && b == b'#' && (i == 0 || bytes[i - 1] == b'\n' || bytes[i - 1].is_ascii_whitespace()))
            || (b == b'-' && i + 1 < len && bytes[i + 1] == b'-' && (lower == "lua" || is_sql))
        {
            let start = i;
            while i < len && bytes[i] != b'\n' {
                i += 1;
            }
            spans.push((start, i, SLOT_COMMENT));
            continue;
        }
        // Block comment /* ... */
        if b == b'/' && i + 1 < len && bytes[i + 1] == b'*' {
            let start = i;
            i += 2;
            while i + 1 < len && !(bytes[i] == b'*' && bytes[i + 1] == b'/') {
                i += 1;
            }
            i = (i + 2).min(len);
            spans.push((start, i, SLOT_COMMENT));
            continue;
        }
        // Strings "..." or '...' (and SQL backtick identifiers)
        if b == b'"' || b == b'\'' || (is_sql && b == b'`') {
            let quote = b;
            let start = i;
            i += 1;
            while i < len {
                if bytes[i] == b'\\' && i + 1 < len {
                    i += 2;
                    continue;
                }
                if bytes[i] == quote {
                    i += 1;
                    break;
                }
                if bytes[i] == b'\n' {
                    break;
                }
                i += 1;
            }
            spans.push((start, i, SLOT_STRING));
            continue;
        }
        // Numbers
        if b.is_ascii_digit()
            && (i == 0 || !(bytes[i - 1].is_ascii_alphanumeric() || bytes[i - 1] == b'_'))
        {
            let start = i;
            while i < len
                && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'.' || bytes[i] == b'_')
            {
                i += 1;
            }
            spans.push((start, i, SLOT_NUMBER));
            continue;
        }
        // Identifiers / Keywords / Types / Functions
        if b.is_ascii_alphabetic() || b == b'_' || b == b'@' || b == b'$' {
            let start = i;
            i += 1;
            while i < len && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_') {
                i += 1;
            }
            let word = &code[start..i];
            if word.starts_with('@') {
                spans.push((start, i, SLOT_META));
            } else if word.starts_with('$') {
                spans.push((start, i, SLOT_FUNCTION));
            } else if is_sql {
                let upper = word.to_ascii_uppercase();
                if is_sql_keyword(&upper) {
                    spans.push((start, i, SLOT_KEYWORD));
                } else if is_sql_type(&upper) {
                    spans.push((start, i, SLOT_TYPE));
                } else if matches!(upper.as_str(), "TRUE" | "FALSE" | "NULL") {
                    spans.push((start, i, SLOT_NUMBER));
                } else if i < len && bytes[i] == b'(' {
                    spans.push((start, i, SLOT_FUNCTION));
                }
            } else if (is_swift && is_swift_keyword(word)) || is_generic_keyword(word) {
                spans.push((start, i, SLOT_KEYWORD));
            } else if is_generic_literal(word) {
                spans.push((start, i, SLOT_NUMBER));
            } else if i < len && bytes[i] == b'(' {
                spans.push((start, i, SLOT_FUNCTION));
            } else if word.as_bytes()[0].is_ascii_uppercase()
                && word.bytes().any(|c| c.is_ascii_lowercase())
            {
                spans.push((start, i, SLOT_TYPE));
            }
            continue;
        }
        i += 1;
    }

    normalize_byte_spans_to_u16(code, spans)
}

fn is_sql_keyword(u: &str) -> bool {
    matches!(
        u,
        "SELECT" | "FROM" | "WHERE" | "AND" | "OR" | "NOT" | "IN" | "IS" | "AS"
            | "JOIN" | "INNER" | "LEFT" | "RIGHT" | "FULL" | "OUTER" | "CROSS" | "ON" | "USING"
            | "GROUP" | "BY" | "HAVING" | "ORDER" | "ASC" | "DESC" | "LIMIT" | "OFFSET" | "FETCH"
            | "DISTINCT" | "ALL" | "UNION" | "INTERSECT" | "EXCEPT"
            | "INSERT" | "INTO" | "VALUES" | "UPDATE" | "SET" | "DELETE" | "RETURNING"
            | "CREATE" | "ALTER" | "DROP" | "TABLE" | "INDEX" | "VIEW" | "TRIGGER" | "SCHEMA"
            | "DATABASE" | "IF" | "EXISTS" | "PRIMARY" | "FOREIGN" | "KEY" | "REFERENCES"
            | "UNIQUE" | "CHECK" | "DEFAULT" | "CONSTRAINT" | "CASCADE" | "RESTRICT"
            | "BEGIN" | "COMMIT" | "ROLLBACK" | "TRANSACTION" | "SAVEPOINT"
            | "WITH" | "RECURSIVE" | "CASE" | "WHEN" | "THEN" | "ELSE" | "END"
            | "LIKE" | "ILIKE" | "BETWEEN" | "OVER" | "PARTITION" | "WINDOW"
            | "EXPLAIN" | "ANALYZE" | "VACUUM" | "PRAGMA" | "CONFLICT" | "DO" | "NOTHING"
    )
}

fn is_sql_type(u: &str) -> bool {
    matches!(
        u,
        "INT" | "INTEGER" | "BIGINT" | "SMALLINT" | "TINYINT" | "SERIAL" | "BIGSERIAL"
            | "REAL" | "FLOAT" | "DOUBLE" | "NUMERIC" | "DECIMAL"
            | "TEXT" | "VARCHAR" | "CHAR" | "CHARACTER" | "BLOB" | "BYTEA"
            | "BOOL" | "BOOLEAN" | "DATE" | "TIME" | "TIMESTAMP" | "TIMESTAMPTZ" | "INTERVAL"
            | "JSON" | "JSONB" | "UUID"
    )
}

fn is_swift_keyword(w: &str) -> bool {
    matches!(
        w,
        "actor" | "associatedtype" | "borrowing" | "consuming" | "convenience" | "defer"
            | "deinit" | "extension" | "fallthrough" | "fileprivate" | "guard" | "indirect"
            | "init" | "inout" | "internal" | "lazy" | "mutating" | "nonisolated"
            | "nonmutating" | "open" | "operator" | "optional" | "override" | "protocol"
            | "repeat" | "required" | "rethrows" | "self" | "Self" | "some" | "any"
            | "subscript" | "super" | "throws" | "typealias" | "unowned" | "weak" | "where"
    )
}

fn highlight_diff_lines(code: &str) -> Vec<u32> {
    let mut spans = Vec::new();
    let mut offset = 0usize;
    for raw_line in code.split_inclusive('\n') {
        let end = offset + raw_line.len();
        let line = raw_line.trim_end_matches(['\r', '\n']);
        let line_end = offset + line.len();
        if line.starts_with("@@") {
            spans.push((offset, line_end, SLOT_META));
        } else if line.starts_with("+++") || line.starts_with("---") || line.starts_with("diff ") {
            spans.push((offset, line_end, SLOT_KEYWORD));
        } else if line.starts_with('+') {
            spans.push((offset, line_end, SLOT_ADDITION));
        } else if line.starts_with('-') {
            spans.push((offset, line_end, SLOT_DELETION));
        }
        offset = end;
    }
    normalize_byte_spans_to_u16(code, spans)
}

fn is_generic_keyword(w: &str) -> bool {
    matches!(
        w,
        "if" | "else"
            | "elif"
            | "for"
            | "while"
            | "do"
            | "switch"
            | "case"
            | "default"
            | "break"
            | "continue"
            | "return"
            | "yield"
            | "try"
            | "catch"
            | "finally"
            | "throw"
            | "fn"
            | "func"
            | "function"
            | "def"
            | "end"
            | "class"
            | "struct"
            | "enum"
            | "interface"
            | "trait"
            | "impl"
            | "pub"
            | "public"
            | "private"
            | "protected"
            | "static"
            | "const"
            | "let"
            | "var"
            | "val"
            | "final"
            | "import"
            | "export"
            | "from"
            | "as"
            | "use"
            | "package"
            | "namespace"
            | "new"
            | "async"
            | "await"
            | "in"
            | "of"
            | "is"
            | "not"
            | "and"
            | "or"
            | "FROM"
            | "RUN"
            | "COPY"
            | "ADD"
            | "ENV"
            | "WORKDIR"
            | "EXPOSE"
            | "CMD"
            | "ENTRYPOINT"
            | "ARG"
    )
}

fn is_generic_literal(w: &str) -> bool {
    matches!(w, "true" | "false" | "null" | "nil" | "None" | "True" | "False")
}

/// Global LRU cache for single-shot highlights (code blocks, tool panels, diff views).
static HIGHLIGHT_CACHE: OnceLock<Mutex<LruCache<(String, String), Vec<u32>>>> = OnceLock::new();

/// Highlights `code` in `language` (or auto-guesses if `None`), returning flat UTF-16 triples
/// `[u16_start, u16_end, slot_id, ...]`.
pub fn highlight_code(language: Option<&str>, code: &str) -> Vec<u32> {
    if code.is_empty() || code.len() > MAX_FULL_HIGHLIGHT_BYTES {
        return Vec::new();
    }
    if let Some(lang) = language {
        if is_plain_language(lang) {
            return Vec::new();
        }
    }
    let resolved_name: String = match language.map(|s| s.trim()).filter(|s| !s.is_empty()) {
        Some(l) => l.to_ascii_lowercase(),
        None => match guess_language(code) {
            Some(g) => g.to_string(),
            None => return Vec::new(),
        },
    };

    // Use LRU cache for medium-sized blocks (<= 32 KiB) to avoid holding huge blobs.
    let cacheable = code.len() <= 32 * 1024;
    if cacheable {
        let cache = HIGHLIGHT_CACHE.get_or_init(|| {
            Mutex::new(LruCache::new(
                NonZeroUsize::new(HIGHLIGHT_CACHE_CAPACITY).unwrap(),
            ))
        });
        if let Ok(mut guard) = cache.lock() {
            if let Some(hit) = guard.get(&(resolved_name.clone(), code.to_string())) {
                return hit.clone();
            }
        }
    }

    let result = if let Some(ts_lang) = resolve_ts_language(Some(&resolved_name)) {
        let compiled = get_compiled(ts_lang);
        let mut parser = Parser::new();
        if parser.set_language(&compiled.language).is_ok() {
            if let Some(tree) = parser.parse(code, None) {
                collect_query_highlights(compiled, &tree, code, 0..code.len())
            } else {
                highlight_fallback(&resolved_name, code)
            }
        } else {
            highlight_fallback(&resolved_name, code)
        }
    } else {
        highlight_fallback(&resolved_name, code)
    };

    if cacheable {
        if let Some(cache) = HIGHLIGHT_CACHE.get() {
            if let Ok(mut guard) = cache.lock() {
                guard.put((resolved_name, code.to_string()), result.clone());
            }
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn all_20_tree_sitter_languages_compile_and_highlight() {
        let samples: &[(TsLang, &str)] = &[
            (TsLang::Rust, "pub fn main() { let x = 42; /* hi */ println!(\"ok\"); }"),
            (TsLang::Dart, "void main() { final s = 'hello'; print(42); }"),
            (TsLang::Python, "def fib(n: int) -> int:\n    return 1 if n <= 1 else n\n"),
            (TsLang::TypeScript, "const greet = (name: string): number => 42;"),
            (TsLang::Tsx, "export const App = () => <div className=\"x\">{42}</div>;"),
            (TsLang::JavaScript, "function add(a, b) { return a + 'ok'; }"),
            (TsLang::Json, "{\"key\": 123, \"ok\": true}"),
            (TsLang::Yaml, "name: phase\ncount: 42\n"),
            (TsLang::Toml, "[package]\nname = \"phase\"\nversion = 1\n"),
            (TsLang::Bash, "echo \"hello $HOME\" | grep -i phase"),
            (TsLang::C, "int main(void) { return 0; }"),
            (TsLang::Cpp, "class Foo { public: int bar() { return 1; } };"),
            (TsLang::Go, "package main\nfunc main() { x := \"hi\" }\n"),
            (TsLang::Java, "public class A { int x = 1; }"),
            (TsLang::Kotlin, "fun main() { val x = \"相月\" }"),
            (TsLang::Html, "<div class=\"a\">Hello</div>"),
            (TsLang::Css, ".box { color: #fff; margin: 8px; }"),
            (TsLang::Markdown, "# Title\n\nParagraph text\n"),
        ];
        assert_eq!(samples.len(), TsLang::ALL.len());
        for &(lang, sample) in samples {
            let compiled = get_compiled(lang);
            assert!(
                compiled.query.pattern_count() > 0,
                "Query failed to compile for {:?}",
                lang
            );
            let hl = highlight_code(Some(lang.canonical_name()), sample);
            assert_eq!(hl.len() % 3, 0);
            assert!(
                !hl.is_empty(),
                "Expected non-empty highlights for {:?}",
                lang
            );
            let u16_len = crate::utf16::str_u16_len(sample);
            let mut prev_end = 0u32;
            for chunk in hl.chunks_exact(3) {
                assert!(chunk[0] < chunk[1], "invalid range for {:?}", lang);
                assert!(chunk[0] >= prev_end, "overlapping spans for {:?}", lang);
                assert!(chunk[1] <= u16_len, "out-of-bounds u16 for {:?}", lang);
                prev_end = chunk[1];
            }
        }
        // Verify dedicated zero-bloat Rust lexers for SQL and Swift.
        for &(lang, sample) in &[
            ("swift", "@MainActor func greet() -> String { return \"hi\" }"),
            ("sql", "SELECT id, name FROM users WHERE id = 1; -- comment"),
        ] {
            let hl = highlight_code(Some(lang), sample);
            assert_eq!(hl.len() % 3, 0);
            assert!(!hl.is_empty(), "Expected non-empty highlights for {lang}");
        }
    }

    #[test]
    fn incremental_highlight_matches_full_on_utf16_multibyte() {
        let full = "fn main() {\n    let s = \"相月😀测试\";\n    let n = 42;\n    println!(\"{}\", s);\n}\n";
        let mut inc = IncrementalHighlighter::new(TsLang::Rust).unwrap();
        let mut cur = String::new();
        let mut last = Vec::new();
        for ch in full.chars() {
            cur.push(ch);
            last = inc.update(&cur);
        }
        let fresh = highlight_code(Some("rust"), full);
        assert_eq!(last, fresh);
    }

    #[test]
    fn plain_language_returns_empty() {
        assert!(highlight_code(Some("plain"), "fn main() {}").is_empty());
        assert!(highlight_code(Some("log"), "ERROR 123").is_empty());
    }
}
