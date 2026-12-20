use std::collections::BTreeMap;

use serde_json::{Map, Value};

use crate::error::map_protocol_error;
use crate::proto::native_search::NativeSearchBlockState;
use crate::proto::part_assembler::PartAssembler;
use crate::proto::{ApiProtocol, ProtoEvent, ProtocolStreamDecoder};
use crate::think_tag::ThinkTagSplitter;
use crate::usage::UsageDecoder;

const SEARCH_KEY: u64 = u64::MAX - 1;

/// OpenAI Chat Completions SSE stream decoder with exact parity to
/// `lib/providers/openai_completions/sse_decoder.dart`.
pub struct OpenAiCompletionsDecoder {
    parts: PartAssembler,
    think: ThinkTagSplitter,
    usage_decoder: UsageDecoder,
    details: BTreeMap<i64, Map<String, Value>>,
    search: Option<NativeSearchBlockState>,
    terminated: bool,
    finished: bool,
    normal_finish: Option<bool>,
    truncated: bool,
}

impl Default for OpenAiCompletionsDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl OpenAiCompletionsDecoder {
    pub fn new() -> Self {
        Self {
            parts: PartAssembler::new(),
            think: ThinkTagSplitter::new(),
            usage_decoder: UsageDecoder::new(ApiProtocol::OpenaiCompletions),
            details: BTreeMap::new(),
            search: None,
            terminated: false,
            finished: false,
            normal_finish: None,
            truncated: false,
        }
    }

    fn finish_with(&mut self, complete: Option<bool>) -> Vec<ProtoEvent> {
        if self.is_done() {
            return Vec::new();
        }
        let mut out = Vec::new();
        let (tail_content, tail_reasoning) = self.think.flush();
        if !tail_reasoning.is_empty() {
            self.parts.reasoning(0, &tail_reasoning, None, &mut out);
        }
        if !tail_content.is_empty() {
            self.parts.text(0, &tail_content, &mut out);
        }
        self.finished = true;
        let resolved_complete = complete.unwrap_or(self.normal_finish == Some(true));
        self.parts
            .finish(None, resolved_complete, self.truncated, &mut out);
        out
    }

    fn parse_choice(&mut self, choice: &Map<String, Value>, out: &mut Vec<ProtoEvent>) {
        if let Some(reason) = choice.get("finish_reason").and_then(Value::as_str) {
            self.normal_finish = Some(matches!(reason, "stop" | "tool_calls" | "function_call"));
            self.truncated = reason == "length";
        }
        if let Some(message) = choice.get("message").and_then(Value::as_object) {
            self.parse_annotations(message.get("annotations"));
            self.parse_search_info(message.get("search_info"));
        }
        let Some(delta) = choice.get("delta").and_then(Value::as_object) else {
            return;
        };
        self.parse_annotations(delta.get("annotations"));
        self.parse_search_info(delta.get("search_info"));

        if let Some((text, provider_data)) = self.parse_reasoning(delta) {
            self.parts.reasoning(0, &text, provider_data, out);
        }

        if let Some(content) = delta.get("content").and_then(Value::as_str) {
            if !content.is_empty() {
                let (c, r) = self.think.push(content);
                if !r.is_empty() {
                    self.parts.reasoning(0, &r, None, out);
                }
                if !c.is_empty() {
                    self.parts.text(0, &c, out);
                }
            }
        }

        if let Some(calls) = delta.get("tool_calls").and_then(Value::as_array) {
            for call in calls {
                let Some(call_obj) = call.as_object() else {
                    continue;
                };
                let index = call_obj
                    .get("index")
                    .and_then(Value::as_u64)
                    .unwrap_or(0);
                let call_id = call_obj
                    .get("id")
                    .and_then(Value::as_str)
                    .map(ToString::to_string);
                let func = call_obj.get("function").and_then(Value::as_object);
                let tool_name = func
                    .and_then(|f| f.get("name"))
                    .and_then(Value::as_str)
                    .map(ToString::to_string);
                let arguments_fragment = func
                    .and_then(|f| f.get("arguments"))
                    .and_then(Value::as_str)
                    .map(ToString::to_string);
                self.parts
                    .tool_call(index, call_id, tool_name, arguments_fragment, None, out);
            }
        }
    }

    fn parse_reasoning(
        &mut self,
        delta: &Map<String, Value>,
    ) -> Option<(String, Option<Map<String, Value>>)> {
        let mut field_text: Option<&str> = None;
        let mut field_name: Option<&str> = None;
        for field in ["reasoning_content", "reasoning", "reasoning_text"] {
            if let Some(text) = delta.get(field).and_then(Value::as_str) {
                if !text.is_empty() {
                    field_text = Some(text);
                    field_name = Some(field);
                    break;
                }
            }
        }
        let mut details_text = String::new();
        if let Some(details) = delta.get("reasoning_details").and_then(Value::as_array) {
            self.accumulate_details(details);
            if field_text.is_none() {
                for detail in details {
                    let Some(obj) = detail.as_object() else {
                        continue;
                    };
                    match obj.get("type").and_then(Value::as_str) {
                        Some("reasoning.text") => {
                            if let Some(text) = obj.get("text").and_then(Value::as_str) {
                                details_text.push_str(text);
                            }
                        }
                        Some("reasoning.summary") => {
                            if let Some(summary) = obj.get("summary").and_then(Value::as_str) {
                                details_text.push_str(summary);
                            }
                        }
                        _ => {}
                    }
                }
            }
        }
        let text = match field_text {
            Some(t) => t.to_string(),
            None => details_text,
        };
        if text.is_empty() && self.details.is_empty() {
            return None;
        }
        let mut pd = Map::new();
        if let Some(field) = field_name {
            pd.insert("field".to_string(), Value::String(field.to_string()));
        }
        if !self.details.is_empty() {
            let ordered: Vec<Value> = self
                .details
                .values()
                .cloned()
                .map(Value::Object)
                .collect();
            pd.insert("details".to_string(), Value::Array(ordered));
        }
        let provider_data = if pd.is_empty() { None } else { Some(pd) };
        Some((text, provider_data))
    }

    fn accumulate_details(&mut self, details: &[Value]) {
        for detail in details {
            let Some(entry) = detail.as_object() else {
                continue;
            };
            let key = entry
                .get("index")
                .and_then(Value::as_i64)
                .unwrap_or(self.details.len() as i64);
            let Some(existing) = self.details.get_mut(&key) else {
                self.details.insert(key, entry.clone());
                continue;
            };
            for field in ["text", "summary", "data"] {
                if let Some(fragment) = entry.get(field).and_then(Value::as_str) {
                    if fragment.is_empty() {
                        continue;
                    }
                    let next = match existing.get(field).and_then(Value::as_str) {
                        Some(cur) => format!("{cur}{fragment}"),
                        None => fragment.to_string(),
                    };
                    existing.insert(field.to_string(), Value::String(next));
                }
            }
            for field in ["type", "id", "signature"] {
                if let Some(val) = entry.get(field) {
                    if !val.is_null() {
                        existing.insert(field.to_string(), val.clone());
                    }
                }
            }
        }
    }

    fn ensure_search(&mut self) -> &mut NativeSearchBlockState {
        self.search
            .get_or_insert_with(|| NativeSearchBlockState::new(None, "completed"))
    }

    fn parse_top_level_search(&mut self, obj: &Map<String, Value>) {
        self.parse_search_info(obj.get("search_info"));
        self.parse_zhipu_web_search(obj.get("web_search"));
        self.parse_search_results(obj.get("search_results"));
        self.parse_citations(obj.get("citations"));
    }

    fn parse_annotations(&mut self, value: Option<&Value>) {
        let Some(items) = value.and_then(Value::as_array) else {
            return;
        };
        for item in items {
            let Some(obj) = item.as_object() else {
                continue;
            };
            if obj.get("type").and_then(Value::as_str) != Some("url_citation") {
                continue;
            }
            let src = obj
                .get("url_citation")
                .and_then(Value::as_object)
                .unwrap_or(obj);
            let Some(url) = src.get("url").and_then(Value::as_str) else {
                continue;
            };
            if url.trim().is_empty() {
                continue;
            }
            let title = src.get("title").and_then(Value::as_str);
            let snippet = src
                .get("content")
                .and_then(Value::as_str)
                .or_else(|| src.get("snippet").and_then(Value::as_str));
            self.ensure_search()
                .add_source(Some(url), title, snippet, None);
        }
    }

    fn parse_search_info(&mut self, value: Option<&Value>) {
        let Some(results) = value
            .and_then(Value::as_object)
            .and_then(|o| o.get("search_results"))
            .and_then(Value::as_array)
        else {
            return;
        };
        for item in results {
            let Some(obj) = item.as_object() else {
                continue;
            };
            let Some(url) = obj.get("url").and_then(Value::as_str) else {
                continue;
            };
            if url.trim().is_empty() {
                continue;
            }
            let title = obj.get("title").and_then(Value::as_str);
            let snippet = obj
                .get("snippet")
                .and_then(Value::as_str)
                .or_else(|| obj.get("site_name").and_then(Value::as_str));
            self.ensure_search()
                .add_source(Some(url), title, snippet, None);
        }
    }

    fn parse_zhipu_web_search(&mut self, value: Option<&Value>) {
        let Some(items) = value.and_then(Value::as_array) else {
            return;
        };
        for item in items {
            let Some(obj) = item.as_object() else {
                continue;
            };
            let url = obj
                .get("link")
                .and_then(Value::as_str)
                .or_else(|| obj.get("url").and_then(Value::as_str));
            let Some(url) = url else {
                continue;
            };
            if url.trim().is_empty() {
                continue;
            }
            let title = obj.get("title").and_then(Value::as_str);
            let snippet = obj
                .get("content")
                .and_then(Value::as_str)
                .or_else(|| obj.get("snippet").and_then(Value::as_str));
            let published_at = obj.get("publish_date").and_then(Value::as_str);
            self.ensure_search()
                .add_source(Some(url), title, snippet, published_at);
        }
    }

    fn parse_search_results(&mut self, value: Option<&Value>) {
        let Some(items) = value.and_then(Value::as_array) else {
            return;
        };
        for item in items {
            let Some(obj) = item.as_object() else {
                continue;
            };
            let Some(url) = obj.get("url").and_then(Value::as_str) else {
                continue;
            };
            if url.trim().is_empty() {
                continue;
            }
            let title = obj.get("title").and_then(Value::as_str);
            let snippet = obj.get("snippet").and_then(Value::as_str);
            let published_at = obj
                .get("date")
                .and_then(Value::as_str)
                .or_else(|| obj.get("last_updated").and_then(Value::as_str));
            self.ensure_search()
                .add_source(Some(url), title, snippet, published_at);
        }
    }

    fn parse_citations(&mut self, value: Option<&Value>) {
        let Some(items) = value.and_then(Value::as_array) else {
            return;
        };
        for item in items {
            if let Some(url) = item.as_str() {
                if !url.trim().is_empty() {
                    self.ensure_search().add_source(Some(url), None, None, None);
                }
            } else if let Some(obj) = item.as_object() {
                let url = obj
                    .get("url")
                    .and_then(Value::as_str)
                    .or_else(|| obj.get("link").and_then(Value::as_str));
                let Some(url) = url else {
                    continue;
                };
                if url.trim().is_empty() {
                    continue;
                }
                let title = obj.get("title").and_then(Value::as_str);
                let snippet = obj.get("snippet").and_then(Value::as_str);
                self.ensure_search()
                    .add_source(Some(url), title, snippet, None);
            }
        }
    }

    fn emit_search_if_dirty(&mut self, out: &mut Vec<ProtoEvent>) {
        let snapshot = match self.search.as_mut() {
            Some(state) if state.has_content() && state.should_emit() => {
                Some(state.take_snapshot())
            }
            _ => None,
        };
        if let Some(data) = snapshot {
            self.parts
                .provider(SEARCH_KEY, "openai_completions", data, true, out);
        }
    }
}

impl ProtocolStreamDecoder for OpenAiCompletionsDecoder {
    fn is_done(&self) -> bool {
        self.terminated || self.finished
    }

    fn parse(&mut self, payload: &str) -> Vec<ProtoEvent> {
        if self.is_done() {
            return Vec::new();
        }
        let data = payload.trim();
        if data.is_empty() {
            return Vec::new();
        }
        if data == "[DONE]" {
            let complete = Some(self.normal_finish.unwrap_or(true));
            return self.finish_with(complete);
        }
        let Ok(decoded) = serde_json::from_str::<Value>(data) else {
            return Vec::new();
        };
        let Some(obj) = decoded.as_object() else {
            return Vec::new();
        };
        let mut out = Vec::new();
        if let Some(model) = obj.get("model").and_then(Value::as_str) {
            if !model.is_empty() {
                out.push(ProtoEvent::ResponseModel(model.to_string()));
            }
        }
        if let Some(error) = obj.get("error") {
            if !error.is_null() {
                self.terminated = true;
                out.push(ProtoEvent::ResponseError(map_protocol_error(error)));
                return out;
            }
        }
        if let Some(usage) = self.usage_decoder.add(obj.get("usage")) {
            out.push(ProtoEvent::Usage(usage));
        }
        self.parse_top_level_search(obj);
        if let Some(first_choice) = obj
            .get("choices")
            .and_then(Value::as_array)
            .and_then(|arr| arr.first())
            .and_then(Value::as_object)
        {
            self.parse_choice(first_choice, &mut out);
        }
        self.emit_search_if_dirty(&mut out);
        out
    }

    fn finish(&mut self) -> Vec<ProtoEvent> {
        self.finish_with(None)
    }
}
