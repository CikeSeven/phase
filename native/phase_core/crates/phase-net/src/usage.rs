use std::collections::{BTreeMap, BTreeSet};

use serde_json::{Map, Value};

use crate::proto::ApiProtocol;

/// Normalized token usage field matching Dart `UsageField`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[repr(u8)]
pub enum UsageField {
    PromptTokens = 0,
    UncachedInputTokens = 1,
    CacheReadTokens = 2,
    CacheWriteTokens = 3,
    OutputTokens = 4,
    ReasoningTokens = 5,
    TotalTokens = 6,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum UsageSource {
    Reported = 0,
    Derived = 1,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TokenUsageData {
    pub prompt_tokens: Option<i64>,
    pub uncached_input_tokens: Option<i64>,
    pub cache_read_tokens: Option<i64>,
    pub cache_write_tokens: Option<i64>,
    pub cache_write_1h_tokens: Option<i64>,
    pub cache_write_30m_tokens: Option<i64>,
    pub cache_write_12h_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
    pub reasoning_tokens: Option<i64>,
    pub total_tokens: Option<i64>,
    pub sources: BTreeMap<UsageField, UsageSource>,
    pub invalid_fields: BTreeSet<UsageField>,
}

/// Cumulative per-request usage normalizer with exact 100% parity to
/// `lib/providers/usage_decoder.dart`.
pub struct UsageDecoder {
    protocol: ApiProtocol,
    raw: Map<String, Value>,
}

impl UsageDecoder {
    pub fn new(protocol: ApiProtocol) -> Self {
        Self {
            protocol,
            raw: Map::new(),
        }
    }

    pub fn add(&mut self, event: Option<&Value>) -> Option<TokenUsageData> {
        let obj = event?.as_object()?;
        deep_merge(&mut self.raw, obj);

        const MAX_COUNT: i64 = 9_007_199_254_740_991;
        let mut counts: BTreeMap<UsageField, i64> = BTreeMap::new();
        let mut sources: BTreeMap<UsageField, UsageSource> = BTreeMap::new();
        let mut invalid: BTreeSet<UsageField> = BTreeSet::new();

        let put_val = |counts: &mut BTreeMap<UsageField, i64>,
                       sources: &mut BTreeMap<UsageField, UsageSource>,
                       invalid: &mut BTreeSet<UsageField>,
                       field: UsageField,
                       value: Option<&Value>,
                       derived: bool| {
            let Some(v) = value else { return };
            if v.is_null() {
                return;
            }
            match json_exact_i64(v) {
                Some(n) if (0..=MAX_COUNT).contains(&n) => {
                    counts.insert(field, n);
                    sources.insert(
                        field,
                        if derived {
                            UsageSource::Derived
                        } else {
                            UsageSource::Reported
                        },
                    );
                }
                _ => {
                    invalid.insert(field);
                }
            }
        };

        let put_int = |counts: &mut BTreeMap<UsageField, i64>,
                       sources: &mut BTreeMap<UsageField, UsageSource>,
                       invalid: &mut BTreeSet<UsageField>,
                       field: UsageField,
                       n: i64,
                       derived: bool| {
            if (0..=MAX_COUNT).contains(&n) {
                counts.insert(field, n);
                sources.insert(
                    field,
                    if derived {
                        UsageSource::Derived
                    } else {
                        UsageSource::Reported
                    },
                );
            } else {
                invalid.insert(field);
            }
        };

        let detail = |key: &str, field: &str| -> Option<&Value> {
            self.raw
                .get(key)
                .and_then(Value::as_object)
                .and_then(|m| m.get(field))
        };

        use UsageField::*;
        let mut write_split = None;
        let mut exact_total = true;
        let mut cache_write_1h_tokens: Option<i64> = None;

        match self.protocol {
            ApiProtocol::OpenaiCompletions => {
                put_val(&mut counts, &mut sources, &mut invalid, PromptTokens, self.raw.get("prompt_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, OutputTokens, self.raw.get("completion_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, CacheWriteTokens, detail("prompt_tokens_details", "cache_write_tokens"), false);
                let cached = detail("prompt_tokens_details", "cached_tokens")
                    .filter(|v| !v.is_null())
                    .or_else(|| self.raw.get("prompt_cache_hit_tokens"));
                put_val(&mut counts, &mut sources, &mut invalid, CacheReadTokens, cached, false);
                put_val(&mut counts, &mut sources, &mut invalid, UncachedInputTokens, self.raw.get("prompt_cache_miss_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, ReasoningTokens, detail("completion_tokens_details", "reasoning_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, TotalTokens, self.raw.get("total_tokens"), false);
            }
            ApiProtocol::OpenaiResponses => {
                put_val(&mut counts, &mut sources, &mut invalid, PromptTokens, self.raw.get("input_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, OutputTokens, self.raw.get("output_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, CacheReadTokens, detail("input_tokens_details", "cached_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, CacheWriteTokens, detail("input_tokens_details", "cache_write_tokens"), false);
                if let Some(split) = detail("input_tokens_details", "cache_write_tokens_details") {
                    let bucket = |name: &str| split.get(name).and_then(json_exact_i64).filter(|n| (0..=MAX_COUNT).contains(n));
                    if let (Some(short), Some(long)) = (bucket("ttl_30m_tokens"), bucket("ttl_12h_tokens")) {
                        if counts.get(&CacheWriteTokens) == Some(&(short + long)) {
                            write_split = Some((short, long));
                        }
                    }
                }
                put_val(&mut counts, &mut sources, &mut invalid, ReasoningTokens, detail("output_tokens_details", "reasoning_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, TotalTokens, self.raw.get("total_tokens"), false);
            }
            ApiProtocol::AnthropicMessages => {
                put_val(&mut counts, &mut sources, &mut invalid, UncachedInputTokens, self.raw.get("input_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, CacheReadTokens, self.raw.get("cache_read_input_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, CacheWriteTokens, self.raw.get("cache_creation_input_tokens"), false);
                put_val(&mut counts, &mut sources, &mut invalid, OutputTokens, self.raw.get("output_tokens"), false);
                if let Some(raw_1h) = detail("cache_creation", "ephemeral_1h_input_tokens").and_then(json_exact_i64) {
                    if (0..=MAX_COUNT).contains(&raw_1h)
                        && counts.get(&CacheWriteTokens).map(|w| raw_1h <= *w).unwrap_or(true)
                    {
                        cache_write_1h_tokens = Some(raw_1h);
                    }
                }
                if let (Some(&u), Some(&r), Some(&w)) = (
                    counts.get(&UncachedInputTokens),
                    counts.get(&CacheReadTokens),
                    counts.get(&CacheWriteTokens),
                ) {
                    put_int(&mut counts, &mut sources, &mut invalid, PromptTokens, u.saturating_add(r).saturating_add(w), true);
                }
            }
            ApiProtocol::GoogleGenerativeAi => {
                put_val(&mut counts, &mut sources, &mut invalid, PromptTokens, self.raw.get("promptTokenCount"), false);
                put_val(&mut counts, &mut sources, &mut invalid, CacheReadTokens, self.raw.get("cachedContentTokenCount"), false);
                put_val(&mut counts, &mut sources, &mut invalid, ReasoningTokens, self.raw.get("thoughtsTokenCount"), false);
                put_val(&mut counts, &mut sources, &mut invalid, TotalTokens, self.raw.get("totalTokenCount"), false);
                if let Some(cand_val) = self.raw.get("candidatesTokenCount").filter(|v| !v.is_null()) {
                    match json_exact_i64(cand_val) {
                        Some(cand) if (0..=MAX_COUNT).contains(&cand) => {
                            if let Some(&q) = counts.get(&ReasoningTokens) {
                                put_int(&mut counts, &mut sources, &mut invalid, OutputTokens, cand.saturating_add(q), true);
                            } else if !invalid.contains(&ReasoningTokens) {
                                if let (Some(&t), Some(&p)) = (counts.get(&TotalTokens), counts.get(&PromptTokens)) {
                                    if t - p == cand {
                                        put_int(&mut counts, &mut sources, &mut invalid, OutputTokens, cand, true);
                                    }
                                }
                            }
                        }
                        _ => {
                            invalid.insert(OutputTokens);
                        }
                    }
                }
                exact_total = false;
            }
        }

        let reject = |counts: &mut BTreeMap<UsageField, i64>,
                      sources: &mut BTreeMap<UsageField, UsageSource>,
                      invalid: &mut BTreeSet<UsageField>,
                      field: UsageField| {
            counts.remove(&field);
            sources.remove(&field);
            invalid.insert(field);
        };

        if let (Some(&p), Some(&r)) = (counts.get(&PromptTokens), counts.get(&CacheReadTokens)) {
            if r > p {
                reject(&mut counts, &mut sources, &mut invalid, CacheReadTokens);
            }
        }
        if let (Some(&o), Some(&q)) = (counts.get(&OutputTokens), counts.get(&ReasoningTokens)) {
            if q > o {
                reject(&mut counts, &mut sources, &mut invalid, ReasoningTokens);
            }
        }
        if self.protocol != ApiProtocol::AnthropicMessages {
            let w = counts.get(&CacheWriteTokens).copied().unwrap_or(0);
            let read = counts.get(&CacheReadTokens).copied().unwrap_or(0);
            if let Some(&p) = counts.get(&PromptTokens) {
                if w + read > p {
                    // If both buckets fit individually, neither is trustworthy.
                    // Keep the raw snapshot for a later partial correction.
                    if w <= p && counts.contains_key(&CacheReadTokens) {
                        reject(&mut counts, &mut sources, &mut invalid, CacheReadTokens);
                    }
                    reject(&mut counts, &mut sources, &mut invalid, CacheWriteTokens);
                    write_split = None;
                }
            }
            if invalid.contains(&CacheWriteTokens) {
                counts.remove(&UncachedInputTokens);
                sources.remove(&UncachedInputTokens);
            } else if let (Some(&p), Some(&r)) = (counts.get(&PromptTokens), counts.get(&CacheReadTokens)) {
                if let Some(&u) = counts.get(&UncachedInputTokens) {
                    if u + r + w != p {
                        reject(&mut counts, &mut sources, &mut invalid, UncachedInputTokens);
                        reject(&mut counts, &mut sources, &mut invalid, CacheReadTokens);
                    }
                } else if !invalid.contains(&UncachedInputTokens) {
                    put_int(&mut counts, &mut sources, &mut invalid, UncachedInputTokens, p - r - w, true);
                }
            }
        }
        if let (Some(&p), Some(&o)) = (counts.get(&PromptTokens), counts.get(&OutputTokens)) {
            let sum = p.saturating_add(o);
            if let Some(&t) = counts.get(&TotalTokens) {
                if if exact_total { t != sum } else { t < sum } {
                    reject(&mut counts, &mut sources, &mut invalid, TotalTokens);
                }
            } else if !invalid.contains(&TotalTokens) {
                put_int(&mut counts, &mut sources, &mut invalid, TotalTokens, sum, true);
            }
        }
        if let Some(&t) = counts.get(&TotalTokens) {
            let less_than_p = counts.get(&PromptTokens).map(|&p| t < p).unwrap_or(false);
            let less_than_o = counts.get(&OutputTokens).map(|&o| t < o).unwrap_or(false);
            if less_than_p || less_than_o {
                reject(&mut counts, &mut sources, &mut invalid, TotalTokens);
            }
        }

        Some(TokenUsageData {
            prompt_tokens: counts.get(&PromptTokens).copied(),
            uncached_input_tokens: counts.get(&UncachedInputTokens).copied(),
            cache_read_tokens: counts.get(&CacheReadTokens).copied(),
            cache_write_tokens: counts.get(&CacheWriteTokens).copied(),
            cache_write_1h_tokens,
            cache_write_30m_tokens: write_split.map(|(short, _)| short),
            cache_write_12h_tokens: write_split.map(|(_, long)| long),
            output_tokens: counts.get(&OutputTokens).copied(),
            reasoning_tokens: counts.get(&ReasoningTokens).copied(),
            total_tokens: counts.get(&TotalTokens).copied(),
            sources,
            invalid_fields: invalid,
        })
    }
}

fn json_exact_i64(value: &Value) -> Option<i64> {
    if let Some(n) = value.as_i64() {
        return Some(n);
    }
    if let Some(u) = value.as_u64() {
        return i64::try_from(u).ok();
    }
    None
}

fn deep_merge(target: &mut Map<String, Value>, patch: &Map<String, Value>) {
    for (k, v) in patch {
        if let Some(patch_obj) = v.as_object() {
            if let Some(target_obj) = target.get_mut(k).and_then(Value::as_object_mut) {
                deep_merge(target_obj, patch_obj);
                continue;
            }
        }
        target.insert(k.clone(), v.clone());
    }
}
