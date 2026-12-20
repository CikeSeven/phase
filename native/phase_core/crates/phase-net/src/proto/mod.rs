pub mod anthropic;
pub mod google;
pub mod native_search;
pub mod openai_completions;
pub mod openai_responses;
pub mod part_assembler;

use serde_json::{Map, Value};

use crate::error::NetError;
use crate::usage::TokenUsageData;

/// AI API protocol matching Dart `ApiProtocol` 1:1.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum ApiProtocol {
    OpenaiCompletions = 0,
    OpenaiResponses = 1,
    AnthropicMessages = 2,
    GoogleGenerativeAi = 3,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum PartKind {
    Text = 0,
    Reasoning = 1,
    ToolCall = 2,
    Provider = 3,
}

/// Completed message part emitted in `ProtoEvent::PartEnd`.
#[derive(Debug, Clone, PartialEq)]
pub enum CompletedPart {
    Text {
        part_id: String,
        text: String,
        provider_data: Option<Map<String, Value>>,
    },
    Reasoning {
        part_id: String,
        public_text: String,
        provider_data: Option<Map<String, Value>>,
    },
    ToolCall {
        tool_call_id: String,
        provider_data: Option<Map<String, Value>>,
    },
    Provider {
        part_id: String,
        protocol: String,
        data: Map<String, Value>,
    },
}

/// Typed streaming event matching Dart `ChatChunk` 1:1.
#[derive(Debug, Clone, PartialEq)]
pub enum ProtoEvent {
    PartStart {
        part_id: String,
        kind: PartKind,
    },
    TextDelta {
        part_id: String,
        text: String,
    },
    ReasoningDelta {
        part_id: String,
        text: String,
    },
    ToolCallDelta {
        part_id: String,
        call_id: Option<String>,
        tool_name: Option<String>,
        arguments_fragment: Option<String>,
        provider_data: Option<Map<String, Value>>,
    },
    ProviderDelta {
        part_id: String,
        protocol: String,
        data: Map<String, Value>,
    },
    PartEnd {
        part_id: String,
        part: CompletedPart,
    },
    Usage(TokenUsageData),
    ResponseEnd {
        cache_comparison: Option<Map<String, Value>>,
        has_visible_content: bool,
        complete: bool,
        truncated: bool,
    },
    ResponseError(NetError),
    ResponseModel(String),
}

pub trait ProtocolStreamDecoder: Send {
    fn is_done(&self) -> bool;
    fn parse(&mut self, payload: &str) -> Vec<ProtoEvent>;
    fn finish(&mut self) -> Vec<ProtoEvent>;
}

pub fn create_decoder(protocol: ApiProtocol) -> Box<dyn ProtocolStreamDecoder> {
    match protocol {
        ApiProtocol::OpenaiCompletions => {
            Box::new(openai_completions::OpenAiCompletionsDecoder::new())
        }
        ApiProtocol::OpenaiResponses => Box::new(openai_responses::OpenAiResponsesDecoder::new()),
        ApiProtocol::AnthropicMessages => Box::new(anthropic::AnthropicDecoder::new()),
        ApiProtocol::GoogleGenerativeAi => Box::new(google::GoogleDecoder::new()),
    }
}
