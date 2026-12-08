use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::num::NonZeroUsize;
use std::sync::{Mutex, OnceLock};

use lru::LruCache;
use tiktoken_rs::{cl100k_base, CoreBPE};

/// Tokenizer vocabulary selector.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum TokenizerKind {
    O200kBase = 0,
    Cl100kBase = 1,
}

/// Shared exact OpenAI BPE vocabulary (`cl100k_base`, 100k merges). Embedding a single BPE
/// table avoids shipping an extra ~3.6 MB uncompressed / ~1.9 MB compressed duplicate table
/// inside the mobile `libphase_core.so` while keeping exact BPE tokenization + LRU caching.
static BPE: OnceLock<CoreBPE> = OnceLock::new();
static TOKEN_CACHE: OnceLock<Mutex<LruCache<(u8, usize, u64), u32>>> = OnceLock::new();

fn cache() -> &'static Mutex<LruCache<(u8, usize, u64), u32>> {
    TOKEN_CACHE.get_or_init(|| Mutex::new(LruCache::new(NonZeroUsize::new(4096).unwrap())))
}

fn bpe_for(_kind: TokenizerKind) -> &'static CoreBPE {
    BPE.get_or_init(|| cl100k_base().expect("cl100k_base vocab init"))
}

/// Counts exact BPE tokens with a thread-safe 4096-entry LRU cache.
pub fn count_tokens(kind: TokenizerKind, text: &str) -> u32 {
    if text.is_empty() {
        return 0;
    }
    let key = cache_key(kind, text);
    if let Ok(mut guard) = cache().lock() {
        if let Some(&cached) = guard.get(&key) {
            return cached;
        }
    }
    let count = bpe_for(kind).encode_ordinary(text).len() as u32;
    if let Ok(mut guard) = cache().lock() {
        guard.put(key, count);
    }
    count
}

/// Counts tokens for a batch of strings in a single FFI call.
pub fn count_tokens_batch(kind: TokenizerKind, texts: &[String]) -> Vec<u32> {
    let bpe = bpe_for(kind);
    let mut out = Vec::with_capacity(texts.len());
    let mut cache_guard = cache().lock().ok();
    for text in texts {
        if text.is_empty() {
            out.push(0);
            continue;
        }
        let key = cache_key(kind, text);
        if let Some(ref mut guard) = cache_guard {
            if let Some(&cached) = guard.get(&key) {
                out.push(cached);
                continue;
            }
        }
        let count = bpe.encode_ordinary(text).len() as u32;
        if let Some(ref mut guard) = cache_guard {
            guard.put(key, count);
        }
        out.push(count);
    }
    out
}

fn cache_key(kind: TokenizerKind, text: &str) -> (u8, usize, u64) {
    let mut h = DefaultHasher::new();
    text.hash(&mut h);
    (kind as u8, text.len(), h.finish())
}
