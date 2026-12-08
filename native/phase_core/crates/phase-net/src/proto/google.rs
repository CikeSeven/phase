use serde_json::{Map, Value};

use crate::error::map_protocol_error;
use crate::proto::part_assembler::PartAssembler;
use crate::proto::{ApiProtocol, ProtoEvent, ProtocolStreamDecoder};
use crate::usage::UsageDecoder;

/// Google Generative AI SSE stream decoder with exact parity to
/// `lib/providers/google_generative_ai/google_decoder.dart`.
pub struct GoogleDecoder {
    parts: PartAssembler,
    usage_decoder: UsageDecoder,
    tool_index: u64,
    terminated: bool,
    finished: bool,
    normal_finish: bool,
}

impl Default for GoogleDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl GoogleDecoder {
    pub fn new() -> Self {
        Self {
            parts: PartAssembler::new(),
            usage_decoder: UsageDecoder::new(ApiProtocol::GoogleGenerativeAi),
            tool_index: 0,
            terminated: false,
            finished: false,
            normal_finish: false,
        }
    }

    fn parse_candidate(&mut self, candidate: &Map<String, Value>, out: &mut Vec<ProtoEvent>) {
        if let Some(parts) = candidate
            .get("content")
            .and_then(Value::as_object)
            .and_then(|c| c.get("parts"))
            .and_then(Value::as_array)
        {
            for part in parts {
                if let Some(obj) = part.as_object() {
                    self.parse_part(obj, out);
                }
            }
        }
        if let Some(reason) = candidate.get("finishReason").and_then(Value::as_str) {
            self.normal_finish = reason == "STOP";
        }
    }

    fn parse_part(&mut self, part: &Map<String, Value>, out: &mut Vec<ProtoEvent>) {
        if let Some(text) = part.get("text").and_then(Value::as_str) {
            if !text.is_empty() {
                if part.get("thought").and_then(Value::as_bool) == Some(true) {
                    self.parts.reasoning(0, text, None, out);
                } else {
                    self.parts.text(0, text, out);
                }
                return;
            }
        }
        if let Some(call) = part.get("functionCall").and_then(Value::as_object) {
            let idx = self.tool_index;
            self.tool_index += 1;
            let provider_data = part
                .get("thoughtSignature")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .map(|sig| {
                    let mut pd = Map::new();
                    pd.insert(
                        "thoughtSignature".to_string(),
                        Value::String(sig.to_string()),
                    );
                    pd
                });
            let call_id = call
                .get("id")
                .and_then(Value::as_str)
                .map(ToString::to_string);
            let tool_name = call
                .get("name")
                .and_then(Value::as_str)
                .map(ToString::to_string);
            let arguments_fragment = call
                .get("args")
                .and_then(Value::as_object)
                .and_then(|m| serde_json::to_string(m).ok());
            self.parts.tool_call(
                idx,
                call_id,
                tool_name,
                arguments_fragment,
                provider_data,
                out,
            );
        }
    }
}

impl ProtocolStreamDecoder for GoogleDecoder {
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

        if let Some(model) = obj.get("modelVersion").and_then(Value::as_str) {
            if !model.is_empty() {
                out.push(ProtoEvent::ResponseModel(model.to_string()));
            }
        }
        if obj.get("error").and_then(Value::as_object).is_some() {
            self.terminated = true;
            out.push(ProtoEvent::ResponseError(map_protocol_error(&decoded)));
            return out;
        }
        if let Some(usage) = self.usage_decoder.add(obj.get("usageMetadata")) {
            out.push(ProtoEvent::Usage(usage));
        }
        if let Some(first_candidate) = obj
            .get("candidates")
            .and_then(Value::as_array)
            .and_then(|arr| arr.first())
            .and_then(Value::as_object)
        {
            self.parse_candidate(first_candidate, &mut out);
        }
        out
    }

    fn finish(&mut self) -> Vec<ProtoEvent> {
        if self.is_done() {
            return Vec::new();
        }
        self.finished = true;
        let mut out = Vec::new();
        self.parts.finish(None, self.normal_finish, &mut out);
        out
    }
}
