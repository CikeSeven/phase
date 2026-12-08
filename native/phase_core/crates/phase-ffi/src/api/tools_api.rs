use std::collections::HashSet;
use std::path::Path;

use phase_tools::{
    compute_line_diff, count_tokens, count_tokens_batch, extract_document_bytes,
    extract_tar_gz_streaming, register_cancel, run_workspace_search, trigger_cancel,
    unregister_cancel, LineDiffKind, SearchRequest, TokenizerKind,
};

#[derive(Debug, Clone)]
pub struct FfiSearchRequest {
    pub op_id: u64,
    pub root_dir: String,
    pub find_files: bool,
    pub pattern: String,
    pub glob: Option<String>,
    pub ignore_case: bool,
    pub literal: bool,
    pub context_lines: u32,
    pub limit: u32,
    pub max_bytes: u32,
    pub max_line_chars: u32,
}

#[derive(Debug, Clone)]
pub struct FfiSearchResult {
    pub output: String,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
}

/// Runs native Rust `ignore` + `grep-searcher` + `globset` search on a blocking worker thread.
pub async fn tools_workspace_search(req: FfiSearchRequest) -> FfiSearchResult {
    let op_id = req.op_id;
    let cancel = register_cancel(op_id);
    let inner = SearchRequest {
        root_dir: req.root_dir,
        find_files: req.find_files,
        pattern: req.pattern,
        glob: req.glob,
        ignore_case: req.ignore_case,
        literal: req.literal,
        context_lines: req.context_lines as usize,
        limit: req.limit as usize,
        max_bytes: req.max_bytes as usize,
        max_line_chars: req.max_line_chars as usize,
    };
    let res = tokio::task::spawn_blocking(move || run_workspace_search(inner, &cancel)).await;
    unregister_cancel(op_id);
    match res {
        Ok(r) => FfiSearchResult {
            output: r.output,
            error_code: r.error_code,
            error_message: r.error_message,
        },
        Err(e) => FfiSearchResult {
            output: String::new(),
            error_code: Some("searchFailed".to_string()),
            error_message: Some(format!("搜索任务异常终止: {e}")),
        },
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn tools_cancel_op(op_id: u64) -> bool {
    trigger_cancel(op_id)
}

#[derive(Debug, Clone)]
pub struct FfiArchiveExtractResult {
    pub total_bytes: u64,
    pub mode_paths: Vec<String>,
    pub mode_values: Vec<u32>,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
}

/// Single-pass streaming `.tar.gz` extraction with zero intermediate `.tar` file on disk.
pub async fn tools_extract_tar_gz(
    op_id: u64,
    archive_path: String,
    dest_dir: String,
    reserved_root_names: Vec<String>,
) -> FfiArchiveExtractResult {
    let cancel = register_cancel(op_id);
    let reserved: HashSet<String> = reserved_root_names.into_iter().collect();
    let res = tokio::task::spawn_blocking(move || {
        extract_tar_gz_streaming(
            Path::new(&archive_path),
            Path::new(&dest_dir),
            &reserved,
            &cancel,
            |_| {},
        )
    })
    .await;
    unregister_cancel(op_id);
    match res {
        Ok(Ok(ok)) => FfiArchiveExtractResult {
            total_bytes: ok.total_bytes,
            mode_paths: ok.mode_paths,
            mode_values: ok.mode_values,
            error_code: None,
            error_message: None,
        },
        Ok(Err(err)) => FfiArchiveExtractResult {
            total_bytes: 0,
            mode_paths: Vec::new(),
            mode_values: Vec::new(),
            error_code: Some(err.code),
            error_message: Some(err.message),
        },
        Err(e) => FfiArchiveExtractResult {
            total_bytes: 0,
            mode_paths: Vec::new(),
            mode_values: Vec::new(),
            error_code: Some("archiveInvalid".to_string()),
            error_message: Some(format!("解压任务异常终止: {e}")),
        },
    }
}

#[derive(Debug, Clone)]
pub struct FfiDocumentResult {
    pub text: String,
    pub truncated: bool,
    pub page_count: u32,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
}

/// Extracts plain text from PDF, DOCX, XLSX, PPTX, or EPUB bytes natively in Rust.
pub async fn tools_extract_document(
    extension: String,
    bytes: Vec<u8>,
    max_characters: u32,
    max_pdf_pages: u32,
) -> FfiDocumentResult {
    let res = tokio::task::spawn_blocking(move || {
        extract_document_bytes(
            &extension,
            &bytes,
            max_characters as usize,
            max_pdf_pages as usize,
        )
    })
    .await;
    match res {
        Ok(Ok(doc)) => FfiDocumentResult {
            text: doc.text,
            truncated: doc.truncated,
            page_count: doc.page_count,
            error_code: None,
            error_message: None,
        },
        Ok(Err(err)) => FfiDocumentResult {
            text: String::new(),
            truncated: false,
            page_count: 0,
            error_code: Some(err.code),
            error_message: Some(err.message),
        },
        Err(e) => FfiDocumentResult {
            text: String::new(),
            truncated: false,
            page_count: 0,
            error_code: Some("parseError".to_string()),
            error_message: Some(format!("文档解析任务异常终止: {e}")),
        },
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiLineDiffKind {
    Context,
    Added,
    Removed,
}

#[derive(Debug, Clone)]
pub struct FfiLineDiffEntry {
    pub kind: FfiLineDiffKind,
    pub text: String,
}

/// Synchronous `imara-diff` Histogram line diff with zero 500x500 matrix degradation.
#[flutter_rust_bridge::frb(sync)]
pub fn tools_line_diff_sync(before: String, after: String) -> Vec<FfiLineDiffEntry> {
    compute_line_diff(&before, &after)
        .into_iter()
        .map(|entry| FfiLineDiffEntry {
            kind: match entry.kind {
                LineDiffKind::Context => FfiLineDiffKind::Context,
                LineDiffKind::Added => FfiLineDiffKind::Added,
                LineDiffKind::Removed => FfiLineDiffKind::Removed,
            },
            text: entry.text,
        })
        .collect()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiTokenizerKind {
    O200kBase,
    Cl100kBase,
}

impl From<FfiTokenizerKind> for TokenizerKind {
    fn from(k: FfiTokenizerKind) -> Self {
        match k {
            FfiTokenizerKind::O200kBase => TokenizerKind::O200kBase,
            FfiTokenizerKind::Cl100kBase => TokenizerKind::Cl100kBase,
        }
    }
}

/// Fast LRU-cached exact BPE token count (`tiktoken-rs`).
#[flutter_rust_bridge::frb(sync)]
pub fn tools_count_tokens_sync(kind: FfiTokenizerKind, text: String) -> u32 {
    count_tokens(kind.into(), &text)
}

/// Single-FFI batch BPE token count for mega-context metering.
#[flutter_rust_bridge::frb(sync)]
pub fn tools_count_tokens_batch_sync(kind: FfiTokenizerKind, texts: Vec<String>) -> Vec<u32> {
    count_tokens_batch(kind.into(), &texts)
}
