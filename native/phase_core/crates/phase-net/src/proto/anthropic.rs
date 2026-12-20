use std::collections::{HashMap, HashSet};

use serde_json::{Map, Value};

use crate::error::map_protocol_error;
use crate::proto::native_search::NativeSearchBlockState;
use crate::proto::part_assembler::PartAssembler;
use crate::proto::{ApiProtocol, ProtoEvent, ProtocolStreamDecoder};
use crate::usage::UsageDecoder;

const CITATION_KEY: u64 = u64::MAX - 1;

struct AnthropicServerSearch {
    state: NativeSearchBlockState,
    input_json: String,
}

/// Anthropic Messages SSE decoder with exact parity to
/// `lib/providers/anthropic_messages/anthropic_decoder.dart`.
pub struct AnthropicDecoder {
    parts: PartAssembler,
    usage_decoder: UsageDecoder,
    server_search_blocks: HashMap<u64, AnthropicServerSearch>,
    server_search_key_by_call_id: HashMap<String, u64>,
    ignored_server_tool_indices: HashSet<u64>,
    result_block_indices: HashSet<u64>,
    last_search_key: Option<u64>,
    citation_search: Option<NativeSearchBlockState>,
    terminated: bool,
    finished: bool,
    normal_finish: Option<bool>,
    truncated: bool,
}

impl Default for AnthropicDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl AnthropicDecoder {
    pub fn new() -> Self {
        Self {
            parts: PartAssembler::new(),
            usage_decoder: UsageDecoder::new(ApiProtocol::AnthropicMessages),
            server_search_blocks: HashMap::new(),
            server_search_key_by_call_id: HashMap::new(),
            ignored_server_tool_indices: HashSet::new(),
            result_block_indices: HashSet::new(),
            last_search_key: None,
            citation_search: None,
            terminated: false,
            finished: false,
            normal_finish: None,
            truncated: false,
        }
    }

    fn finish_with(&mut self, complete: bool) -> Vec<ProtoEvent> {
        if self.is_done() {
            return Vec::new();
        }
        self.finished = true;
        let mut out = Vec::new();
        self.parts.finish(None, complete, self.truncated, &mut out);
        out
    }

    fn parse_block_start(&mut self, event: &Map<String, Value>, out: &mut Vec<ProtoEvent>) {
        let Some(index) = event.get("index").and_then(Value::as_u64) else {
            return;
        };
        let Some(block) = event.get("content_block").and_then(Value::as_object) else {
            return;
        };
        match block.get("type").and_then(Value::as_str) {
            Some("tool_use") => {
                let call_id = block
                    .get("id")
                    .and_then(Value::as_str)
                    .map(ToString::to_string);
                let tool_name = block
                    .get("name")
                    .and_then(Value::as_str)
                    .map(ToString::to_string);
                let arguments_fragment = block
                    .get("input")
                    .and_then(Value::as_object)
                    .filter(|m| !m.is_empty())
                    .and_then(|m| serde_json::to_string(m).ok());
                self.parts
                    .tool_call(index, call_id, tool_name, arguments_fragment, None, out);
            }
            Some("thinking") => {
                let thinking = block
                    .get("thinking")
                    .and_then(Value::as_str)
                    .unwrap_or("");
                let provider_data = block
                    .get("signature")
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
                    .map(|sig| {
                        let mut pd = Map::new();
                        pd.insert("signature".to_string(), Value::String(sig.to_string()));
                        pd
                    });
                self.parts.reasoning(index, thinking, provider_data, out);
            }
            Some("redacted_thinking") => {
                let mut pd = Map::new();
                pd.insert(
                    "type".to_string(),
                    Value::String("redacted_thinking".to_string()),
                );
                if let Some(data) = block.get("data").and_then(Value::as_str) {
                    pd.insert("data".to_string(), Value::String(data.to_string()));
                }
                self.parts.reasoning(index, "", Some(pd), out);
            }
            Some("server_tool_use") => {
                if block.get("name").and_then(Value::as_str) == Some("web_search") {
                    let call_id = block
                        .get("id")
                        .and_then(Value::as_str)
                        .map(ToString::to_string);
                    let mut state = NativeSearchBlockState::new(call_id.clone(), "searching");
                    if let Some(query) = block
                        .get("input")
                        .and_then(Value::as_object)
                        .and_then(|m| m.get("query"))
                        .and_then(Value::as_str)
                    {
                        state.add_query(Some(query));
                    }
                    let snapshot = state.take_snapshot();
                    if let Some(ref cid) = call_id {
                        if !cid.is_empty() {
                            self.server_search_key_by_call_id.insert(cid.clone(), index);
                        }
                    }
                    self.server_search_blocks.insert(
                        index,
                        AnthropicServerSearch {
                            state,
                            input_json: String::new(),
                        },
                    );
                    self.last_search_key = Some(index);
                    self.parts
                        .provider(index, "anthropic_messages", snapshot, true, out);
                } else {
                    self.ignored_server_tool_indices.insert(index);
                }
            }
            Some("web_search_tool_result") => {
                self.result_block_indices.insert(index);
                let tool_use_id = block
                    .get("tool_use_id")
                    .and_then(Value::as_str)
                    .map(ToString::to_string);
                let key = tool_use_id
                    .as_ref()
                    .and_then(|cid| self.server_search_key_by_call_id.get(cid).copied())
                    .unwrap_or(index);
                let entry = self.server_search_blocks.entry(key).or_insert_with(|| {
                    AnthropicServerSearch {
                        state: NativeSearchBlockState::new(tool_use_id.clone(), "completed"),
                        input_json: String::new(),
                    }
                });
                let state = &mut entry.state;
                match block.get("content") {
                    Some(Value::Array(items)) => {
                        for item in items {
                            let Some(obj) = item.as_object() else {
                                continue;
                            };
                            if obj.get("type").and_then(Value::as_str) == Some("web_search_result")
                                || obj.get("url").and_then(Value::as_str).is_some()
                            {
                                state.add_source(
                                    obj.get("url").and_then(Value::as_str),
                                    obj.get("title").and_then(Value::as_str),
                                    obj.get("snippet").and_then(Value::as_str),
                                    obj.get("page_age").and_then(Value::as_str),
                                );
                            }
                        }
                        state.set_status("completed");
                    }
                    Some(Value::Object(err_obj))
                        if err_obj.get("type").and_then(Value::as_str)
                            == Some("web_search_tool_result_error") =>
                    {
                        state.set_status("failed");
                        let code = err_obj
                            .get("error_code")
                            .and_then(Value::as_str)
                            .unwrap_or("web_search_error");
                        state.set_error(Some(code));
                    }
                    _ => {
                        state.set_status("completed");
                    }
                }
                let snapshot = if state.should_emit() {
                    Some(state.take_snapshot())
                } else {
                    None
                };
                self.last_search_key = Some(key);
                if let Some(data) = snapshot {
                    self.parts
                        .provider(key, "anthropic_messages", data, true, out);
                }
            }
            _ => {}
        }
    }

    fn parse_block_delta(&mut self, event: &Map<String, Value>, out: &mut Vec<ProtoEvent>) {
        let Some(index) = event.get("index").and_then(Value::as_u64) else {
            return;
        };
        let Some(delta) = event.get("delta").and_then(Value::as_object) else {
            return;
        };
        match delta.get("type").and_then(Value::as_str) {
            Some("text_delta") => {
                if let Some(text) = delta.get("text").and_then(Value::as_str) {
                    self.parts.text(index, text, out);
                }
            }
            Some("thinking_delta") => {
                if let Some(thinking) = delta.get("thinking").and_then(Value::as_str) {
                    self.parts.reasoning(index, thinking, None, out);
                }
            }
            Some("signature_delta") => {
                if let Some(sig) = delta.get("signature").and_then(Value::as_str) {
                    if !sig.is_empty() {
                        let mut pd = Map::new();
                        pd.insert("signature".to_string(), Value::String(sig.to_string()));
                        self.parts.reasoning(index, "", Some(pd), out);
                    }
                }
            }
            Some("input_json_delta") => {
                if let Some(frag) = delta.get("partial_json").and_then(Value::as_str) {
                    if let Some(server_search) = self.server_search_blocks.get_mut(&index) {
                        server_search.input_json.push_str(frag);
                    } else if !self.ignored_server_tool_indices.contains(&index) {
                        self.parts
                            .tool_call(index, None, None, Some(frag.to_string()), None, out);
                    }
                }
            }
            Some("citations_delta") => {
                if let Some(citation) = delta.get("citation").and_then(Value::as_object) {
                    if citation.get("type").and_then(Value::as_str)
                        == Some("web_search_result_location")
                    {
                        if let Some(url) = citation.get("url").and_then(Value::as_str) {
                            if !url.trim().is_empty() {
                                let title = citation.get("title").and_then(Value::as_str);
                                let snippet = citation.get("cited_text").and_then(Value::as_str);
                                if let Some(last_key) = self.last_search_key {
                                    if let Some(entry) = self.server_search_blocks.get_mut(&last_key)
                                    {
                                        entry.state.add_source(Some(url), title, snippet, None);
                                        if entry.state.should_emit() {
                                            let data = entry.state.take_snapshot();
                                            self.parts.provider(
                                                last_key,
                                                "anthropic_messages",
                                                data,
                                                true,
                                                out,
                                            );
                                        }
                                        return;
                                    }
                                }
                                let state = self.citation_search.get_or_insert_with(|| {
                                    NativeSearchBlockState::new(None, "completed")
                                });
                                state.add_source(Some(url), title, snippet, None);
                                if state.should_emit() {
                                    let data = state.take_snapshot();
                                    self.parts.provider(
                                        CITATION_KEY,
                                        "anthropic_messages",
                                        data,
                                        true,
                                        out,
                                    );
                                }
                            }
                        }
                    }
                }
            }
            _ => {}
        }
    }

    fn handle_block_stop(&mut self, index: u64, out: &mut Vec<ProtoEvent>) {
        if let Some(entry) = self.server_search_blocks.get_mut(&index) {
            let raw = entry.input_json.trim();
            if !raw.is_empty() {
                if let Ok(Value::Object(parsed)) = serde_json::from_str::<Value>(raw) {
                    if let Some(query) = parsed.get("query").and_then(Value::as_str) {
                        entry.state.add_query(Some(query));
                    }
                }
            }
            if entry.state.should_emit() {
                let data = entry.state.take_snapshot();
                self.parts
                    .provider(index, "anthropic_messages", data, true, out);
            }
            return;
        }
        if self.ignored_server_tool_indices.contains(&index)
            || self.result_block_indices.contains(&index)
        {
            return;
        }
        self.parts.close(index, out);
    }
}

impl ProtocolStreamDecoder for AnthropicDecoder {
    fn is_done(&self) -> bool {
        self.terminated || self.finished
    }

    fn parse(&mut self, data: &str) -> Vec<ProtoEvent> {
        if self.is_done() {
            return Vec::new();
        }
        let Ok(decoded) = serde_json::from_str::<Value>(data) else {
            return Vec::new();
        };
        let Some(obj) = decoded.as_object() else {
            return Vec::new();
        };
        let mut out = Vec::new();

        if let Some(model) = obj
            .get("message")
            .and_then(Value::as_object)
            .and_then(|m| m.get("model"))
            .and_then(Value::as_str)
        {
            if !model.is_empty() {
                out.push(ProtoEvent::ResponseModel(model.to_string()));
            }
        }

        match obj.get("type").and_then(Value::as_str) {
            Some("message_start") => {
                if let Some(msg) = obj.get("message").and_then(Value::as_object) {
                    if let Some(u) = self.usage_decoder.add(msg.get("usage")) {
                        out.push(ProtoEvent::Usage(u));
                    }
                }
            }
            Some("content_block_start") => self.parse_block_start(obj, &mut out),
            Some("content_block_delta") => self.parse_block_delta(obj, &mut out),
            Some("content_block_stop") => {
                if let Some(idx) = obj.get("index").and_then(Value::as_u64) {
                    self.handle_block_stop(idx, &mut out);
                }
            }
            Some("message_delta") => {
                if let Some(stop_reason) = obj
                    .get("delta")
                    .and_then(Value::as_object)
                    .and_then(|d| d.get("stop_reason"))
                    .and_then(Value::as_str)
                {
                    self.normal_finish = Some(matches!(
                        stop_reason,
                        "end_turn" | "tool_use" | "stop_sequence" | "pause_turn"
                    ));
                    self.truncated = stop_reason == "max_tokens";
                }
                if let Some(u) = self.usage_decoder.add(obj.get("usage")) {
                    out.push(ProtoEvent::Usage(u));
                }
            }
            Some("message_stop") => {
                let complete = self.normal_finish.unwrap_or(true);
                out.extend(self.finish_with(complete));
            }
            Some("error") => {
                self.terminated = true;
                let err_val = obj.get("error").unwrap_or(&Value::Null);
                out.push(ProtoEvent::ResponseError(map_protocol_error(err_val)));
            }
            _ => {}
        }
        out
    }

    fn finish(&mut self) -> Vec<ProtoEvent> {
        self.finish_with(false)
    }
}
