pub mod blocks;
pub mod chart;
pub mod diff_parser;
pub mod highlight;
pub mod inline;
pub mod ir;
pub mod session;
pub mod svg_sanitize;
pub mod utf16;

use crate::ir::{DocPatch, RenderBlock};
use crate::session::{DocSession, parse_markdown_full};
use lru::LruCache;
use std::collections::HashMap;
use std::num::NonZeroUsize;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};

pub fn version() -> &'static str {
    "0.1.0"
}

const FULL_PARSE_CACHE_CAP: usize = 512;
const MAX_CACHEABLE_DOC_BYTES: usize = 128 * 1024;

static NEXT_SESSION_ID: AtomicU64 = AtomicU64::new(1);
static SESSIONS: OnceLock<Mutex<HashMap<u64, DocSession>>> = OnceLock::new();
static FULL_DOC_CACHE: OnceLock<Mutex<LruCache<String, Vec<RenderBlock>>>> = OnceLock::new();

fn sessions() -> &'static Mutex<HashMap<u64, DocSession>> {
    SESSIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

pub fn create_doc_session() -> u64 {
    let id = NEXT_SESSION_ID.fetch_add(1, Ordering::Relaxed);
    if let Ok(mut map) = sessions().lock() {
        map.insert(id, DocSession::new(id));
    }
    id
}

pub fn push_doc_delta(session_id: u64, chunk: &str) -> Option<DocPatch> {
    let mut map = sessions().lock().ok()?;
    let sess = map.get_mut(&session_id)?;
    Some(sess.push_delta(chunk))
}

pub fn set_doc_text(session_id: u64, text: &str, finished: bool) -> Option<DocPatch> {
    let mut map = sessions().lock().ok()?;
    let sess = map.get_mut(&session_id)?;
    Some(sess.set_text(text, finished))
}

pub fn finish_doc_session(session_id: u64) -> Option<DocPatch> {
    let mut map = sessions().lock().ok()?;
    let sess = map.get_mut(&session_id)?;
    Some(sess.finish())
}

pub fn close_doc_session(session_id: u64) {
    if let Ok(mut map) = sessions().lock() {
        map.remove(&session_id);
    }
}

/// Cached full document parse for completed historical messages.
pub fn parse_markdown_cached(text: &str) -> Vec<RenderBlock> {
    if text.is_empty() {
        return Vec::new();
    }
    if text.len() <= MAX_CACHEABLE_DOC_BYTES {
        let cache = FULL_DOC_CACHE.get_or_init(|| {
            Mutex::new(LruCache::new(
                NonZeroUsize::new(FULL_PARSE_CACHE_CAP).unwrap(),
            ))
        });
        if let Ok(mut guard) = cache.lock() {
            if let Some(hit) = guard.get(text) {
                return hit.clone();
            }
        }
        let parsed = parse_markdown_full(text);
        if let Ok(mut guard) = cache.lock() {
            guard.put(text.to_string(), parsed.clone());
        }
        parsed
    } else {
        parse_markdown_full(text)
    }
}
