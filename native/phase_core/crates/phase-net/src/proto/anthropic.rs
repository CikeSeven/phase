use serde_json::{Map, Value};

use crate::error::map_protocol_error;
use crate::proto::part_assembler::PartAssembler;
use crate::proto::{ApiProtocol, ProtoEvent, ProtocolStreamDecoder};
use crate::usage::UsageDecoder;

/// Anthropic Messages SSE decoder with exact parity to
/// `lib/providers/anthropic_messages/anthropic_decoder.dart`.
pub struct AnthropicDecoder {
    parts: PartAssembler,
    usage_decoder: UsageDecoder,
    terminated: bool,
    finished: bool,
    normal_finish: Option<bool>,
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
            terminated: false,
            finished: false,
            normal_finish: None,
        }
    }

    fn finish_with(&mut self, complete: bool) -> Vec<ProtoEvent> {
        if self.is_done() {
            return Vec::new();
        }
        self.finished = true;
        let mut out = Vec::new();
        self.parts.finish(None, complete, &mut out);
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
                    self.parts
                        .tool_call(index, None, None, Some(frag.to_string()), None, out);
                }
            }
            _ => {}
        }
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
                    self.parts.close(idx, &mut out);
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
                        "end_turn" | "tool_use" | "stop_sequence"
                    ));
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
