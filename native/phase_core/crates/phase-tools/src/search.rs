use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use globset::{GlobBuilder, GlobMatcher};
use grep_regex::RegexMatcherBuilder;
use grep_searcher::{BinaryDetection, SearcherBuilder, Sink, SinkContext, SinkMatch};
use ignore::WalkBuilder;

static CANCEL_FLAGS: OnceLock<Mutex<HashMap<u64, Arc<AtomicBool>>>> = OnceLock::new();

fn cancel_registry() -> &'static Mutex<HashMap<u64, Arc<AtomicBool>>> {
    CANCEL_FLAGS.get_or_init(|| Mutex::new(HashMap::new()))
}

pub fn register_cancel(op_id: u64) -> Arc<AtomicBool> {
    let flag = Arc::new(AtomicBool::new(false));
    if op_id > 0 {
        if let Ok(mut guard) = cancel_registry().lock() {
            guard.insert(op_id, flag.clone());
        }
    }
    flag
}

pub fn trigger_cancel(op_id: u64) -> bool {
    if let Ok(guard) = cancel_registry().lock() {
        if let Some(flag) = guard.get(&op_id) {
            flag.store(true, Ordering::SeqCst);
            return true;
        }
    }
    false
}

pub fn unregister_cancel(op_id: u64) {
    if op_id > 0 {
        if let Ok(mut guard) = cancel_registry().lock() {
            guard.remove(&op_id);
        }
    }
}

#[derive(Debug, Clone)]
pub struct SearchRequest {
    pub root_dir: String,
    pub find_files: bool,
    pub pattern: String,
    pub glob: Option<String>,
    pub ignore_case: bool,
    pub literal: bool,
    pub context_lines: usize,
    pub limit: usize,
    pub max_bytes: usize,
    pub max_line_chars: usize,
}

#[derive(Debug, Clone)]
pub struct SearchResult {
    pub output: String,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
}

impl SearchResult {
    fn ok(output: String) -> Self {
        Self {
            output,
            error_code: None,
            error_message: None,
        }
    }

    fn err(code: &str, message: impl Into<String>) -> Self {
        Self {
            output: String::new(),
            error_code: Some(code.to_string()),
            error_message: Some(message.into()),
        }
    }
}

/// High-speed native Rust workspace search (`find_files` and `grep`) matching
/// `WorkspaceSearch` output format and limits verbatim without PRoot/shell overhead.
pub fn run_workspace_search(req: SearchRequest, cancel: &AtomicBool) -> SearchResult {
    if cancel.load(Ordering::Relaxed) {
        return SearchResult::err("cancelled", "搜索已取消");
    }
    let root = PathBuf::from(&req.root_dir);
    let meta = match std::fs::metadata(&root) {
        Ok(m) => m,
        Err(_) => return SearchResult::err("searchFailed", "搜索路径不存在或类型无效"),
    };
    if req.find_files && !meta.is_dir() {
        return SearchResult::err("searchFailed", "搜索路径不存在或类型无效");
    }
    if !meta.is_dir() && !meta.is_file() {
        return SearchResult::err("searchFailed", "搜索路径不存在或类型无效");
    }

    let limit = req.limit.max(1);
    let max_bytes = req.max_bytes.max(1024);
    let max_line_chars = req.max_line_chars.max(32);

    if req.find_files {
        run_find_files(&root, &req.pattern, limit, max_bytes, cancel)
    } else {
        run_grep(&root, meta.is_file(), &req, limit, max_bytes, max_line_chars, cancel)
    }
}

fn compile_rg_glob(pattern: &str) -> Result<GlobMatcher, String> {
    let trimmed = pattern.trim();
    // Mirror ripgrep `--glob`: bare patterns without `/` match any path component (e.g. `*.dart` -> `**/*.dart`).
    let normalized = if trimmed.contains('/') {
        trimmed.trim_start_matches('/').to_string()
    } else {
        format!("**/{trimmed}")
    };
    let glob = GlobBuilder::new(&normalized)
        .literal_separator(false)
        .build()
        .map_err(|e| format!("无效的 glob 表达式: {e}"))?;
    Ok(glob.compile_matcher())
}

fn run_find_files(
    root: &Path,
    pattern: &str,
    limit: usize,
    max_bytes: usize,
    cancel: &AtomicBool,
) -> SearchResult {
    let matcher = match compile_rg_glob(pattern) {
        Ok(m) => m,
        Err(msg) => return SearchResult::err("searchFailed", msg),
    };

    let mut rows: Vec<String> = Vec::new();
    let mut used_bytes = 0usize;
    let mut count = 0usize;
    let mut limit_reached = false;
    let mut bytes_reached = false;

    let walker = build_walker(root);
    for entry in walker {
        if cancel.load(Ordering::Relaxed) {
            return SearchResult::err("cancelled", "搜索已取消");
        }
        let Ok(dent) = entry else { continue };
        let path = dent.path();
        if path == root {
            continue;
        }
        if !dent.file_type().map(|t| t.is_file()).unwrap_or(false) {
            continue;
        }
        let Ok(rel) = path.strip_prefix(root) else {
            continue;
        };
        let rel_posix = to_posix_path(rel);
        if !matcher.is_match(&rel_posix) {
            continue;
        }
        count += 1;
        let row_bytes = rel_posix.len() + usize::from(!rows.is_empty());
        if used_bytes + row_bytes > max_bytes {
            bytes_reached = true;
            break;
        }
        used_bytes += row_bytes;
        rows.push(rel_posix);
        if count >= limit {
            limit_reached = true;
            break;
        }
    }

    SearchResult::ok(render_output(
        &rows,
        true,
        limit,
        limit_reached,
        bytes_reached,
        false,
    ))
}

fn run_grep(
    root: &Path,
    single_file: bool,
    req: &SearchRequest,
    limit: usize,
    max_bytes: usize,
    max_line_chars: usize,
    cancel: &AtomicBool,
) -> SearchResult {
    let mut rb = RegexMatcherBuilder::new();
    rb.case_insensitive(req.ignore_case)
        .fixed_strings(req.literal);
    let matcher = match rb.build(&req.pattern) {
        Ok(m) => m,
        Err(e) => return SearchResult::err("searchFailed", format!("无效的正则表达式: {e}")),
    };

    let glob_matcher = match req.glob.as_deref() {
        Some(g) if !g.trim().is_empty() => match compile_rg_glob(g) {
            Ok(m) => Some(m),
            Err(msg) => return SearchResult::err("searchFailed", msg),
        },
        _ => None,
    };

    let mut searcher = SearcherBuilder::new()
        .line_number(true)
        .before_context(req.context_lines)
        .after_context(req.context_lines)
        .binary_detection(BinaryDetection::quit(b'\x00'))
        .build();

    let mut state = GrepAccum {
        rows: Vec::new(),
        used_bytes: 0,
        match_count: 0,
        limit,
        max_bytes,
        max_line_chars,
        context_lines: req.context_lines,
        limit_reached: false,
        bytes_reached: false,
        lines_truncated: false,
        stopped: false,
        last_match_line: None,
        cancel,
    };

    if single_file {
        let label = root
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| to_posix_path(root));
        let clean_label = sanitize_label(&label);
        let mut sink = GrepSink {
            label: &clean_label,
            accum: &mut state,
        };
        let _ = searcher.search_path(&matcher, root, &mut sink);
    } else {
        for entry in build_walker(root) {
            if state.stopped || cancel.load(Ordering::Relaxed) {
                break;
            }
            let Ok(dent) = entry else { continue };
            let path = dent.path();
            if path == root || !dent.file_type().map(|t| t.is_file()).unwrap_or(false) {
                continue;
            }
            let Ok(rel) = path.strip_prefix(root) else {
                continue;
            };
            let rel_posix = to_posix_path(rel);
            if let Some(ref gm) = glob_matcher {
                if !gm.is_match(&rel_posix) {
                    continue;
                }
            }
            let clean_label = sanitize_label(&rel_posix);
            state.last_match_line = None;
            let mut sink = GrepSink {
                label: &clean_label,
                accum: &mut state,
            };
            let _ = searcher.search_path(&matcher, path, &mut sink);
            if state.limit_reached || state.bytes_reached {
                break;
            }
        }
    }

    if cancel.load(Ordering::Relaxed) {
        return SearchResult::err("cancelled", "搜索已取消");
    }

    SearchResult::ok(render_output(
        &state.rows,
        false,
        limit,
        state.limit_reached,
        state.bytes_reached,
        state.lines_truncated,
    ))
}

fn build_walker(root: &Path) -> ignore::Walk {
    let mut builder = WalkBuilder::new(root);
    builder
        .hidden(false)
        .follow_links(false)
        .git_ignore(true)
        .git_global(false)
        .git_exclude(true)
        .require_git(false)
        .sort_by_file_path(|a, b| a.cmp(b))
        .filter_entry(|e| e.file_name() != ".git");
    builder.build()
}

struct GrepAccum<'a> {
    rows: Vec<String>,
    used_bytes: usize,
    match_count: usize,
    limit: usize,
    max_bytes: usize,
    max_line_chars: usize,
    context_lines: usize,
    limit_reached: bool,
    bytes_reached: bool,
    lines_truncated: bool,
    stopped: bool,
    last_match_line: Option<u64>,
    cancel: &'a AtomicBool,
}

impl<'a> GrepAccum<'a> {
    fn push_line(&mut self, label: &str, line_num: u64, raw_bytes: &[u8], is_match: bool) -> bool {
        if self.stopped || self.cancel.load(Ordering::Relaxed) {
            self.stopped = true;
            return false;
        }
        let actual_match = is_match && !self.limit_reached;
        if self.limit_reached {
            let max_ctx = self.last_match_line.unwrap_or(0) + self.context_lines as u64;
            if line_num > max_ctx {
                self.stopped = true;
                return false;
            }
        }
        if actual_match {
            self.match_count += 1;
            self.last_match_line = Some(line_num);
        }
        let lossy = String::from_utf8_lossy(raw_bytes);
        let mut text = lossy.replace('\r', "");
        if text.ends_with('\n') {
            text.pop();
        }
        if text.chars().count() > self.max_line_chars {
            let clipped: String = text.chars().take(self.max_line_chars).collect();
            text = format!("{clipped}…");
            self.lines_truncated = true;
        }
        let row = if actual_match {
            format!("{label}:{line_num}: {text}")
        } else {
            format!("{label}-{line_num}- {text}")
        };
        let row_bytes = row.len() + usize::from(!self.rows.is_empty());
        if self.used_bytes + row_bytes > self.max_bytes {
            self.bytes_reached = true;
            self.stopped = true;
            return false;
        }
        self.used_bytes += row_bytes;
        self.rows.push(row);

        if self.match_count >= self.limit {
            self.limit_reached = true;
            if self.context_lines == 0
                || line_num >= self.last_match_line.unwrap_or(0) + self.context_lines as u64
            {
                self.stopped = true;
                return false;
            }
        }
        true
    }
}

struct GrepSink<'a, 'b> {
    label: &'a str,
    accum: &'a mut GrepAccum<'b>,
}

impl Sink for GrepSink<'_, '_> {
    type Error = std::io::Error;

    fn matched(
        &mut self,
        _searcher: &grep_searcher::Searcher,
        mat: &SinkMatch<'_>,
    ) -> Result<bool, Self::Error> {
        let line_num = mat.line_number().unwrap_or(1);
        Ok(self.accum.push_line(self.label, line_num, mat.bytes(), true))
    }

    fn context(
        &mut self,
        _searcher: &grep_searcher::Searcher,
        ctx: &SinkContext<'_>,
    ) -> Result<bool, Self::Error> {
        let line_num = ctx.line_number().unwrap_or(1);
        Ok(self.accum.push_line(self.label, line_num, ctx.bytes(), false))
    }
}

fn to_posix_path(path: &Path) -> String {
    let raw = path.to_string_lossy().replace('\\', "/");
    raw.trim_start_matches("./").to_string()
}

fn sanitize_label(label: &str) -> String {
    label.replace('\r', r"\r").replace('\n', r"\n")
}

fn render_output(
    rows: &[String],
    find_files: bool,
    limit: usize,
    limit_reached: bool,
    bytes_reached: bool,
    lines_truncated: bool,
) -> String {
    let mut notices = Vec::new();
    if limit_reached {
        notices.push(format!(
            "已达到 {limit} {}；增大 limit 或缩小搜索范围",
            if find_files { "项结果" } else { "处匹配" }
        ));
    }
    if bytes_reached {
        notices.push("已达到 50 KiB 输出上限；请缩小 path、pattern 或 glob".to_string());
    }
    if lines_truncated {
        notices.push("长行已截断到 500 字符；使用 read_file 读取原文".to_string());
    }
    let mut parts: Vec<String> = Vec::new();
    if rows.is_empty() {
        parts.push(if find_files {
            "没有匹配的文件".to_string()
        } else {
            "没有匹配内容".to_string()
        });
    } else {
        parts.extend(rows.iter().cloned());
    }
    if !notices.is_empty() {
        parts.push(format!("\n[{}]", notices.join("；")));
    }
    parts.join("\n")
}
