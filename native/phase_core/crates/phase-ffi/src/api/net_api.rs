use std::time::Duration;

use phase_net::{
    cancel_stream, global_pool, register_stream, run_chat_stream, set_system_proxy,
    unregister_stream, ApiProtocol, CompletedPart, HedgingConfig, HttpRequestSpec, NetError,
    NetErrorCategory, PartKind, PoolStats, ProtoEvent, ProxyConfig, ProxyMode, TimeoutConfig,
    TokenUsageData, UsageField, UsageSource,
};
use zeroize::Zeroizing;

use crate::frb_generated::StreamSink;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiApiProtocol {
    OpenaiCompletions,
    OpenaiResponses,
    AnthropicMessages,
    GoogleGenerativeAi,
}

impl From<FfiApiProtocol> for ApiProtocol {
    fn from(v: FfiApiProtocol) -> Self {
        match v {
            FfiApiProtocol::OpenaiCompletions => ApiProtocol::OpenaiCompletions,
            FfiApiProtocol::OpenaiResponses => ApiProtocol::OpenaiResponses,
            FfiApiProtocol::AnthropicMessages => ApiProtocol::AnthropicMessages,
            FfiApiProtocol::GoogleGenerativeAi => ApiProtocol::GoogleGenerativeAi,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiProxyMode {
    System,
    Direct,
    Http,
    Socks5,
}

impl From<FfiProxyMode> for ProxyMode {
    fn from(v: FfiProxyMode) -> Self {
        match v {
            FfiProxyMode::System => ProxyMode::System,
            FfiProxyMode::Direct => ProxyMode::Direct,
            FfiProxyMode::Http => ProxyMode::Http,
            FfiProxyMode::Socks5 => ProxyMode::Socks5,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiNetErrorCategory {
    Network,
    Timeout,
    Auth,
    RateLimit,
    Quota,
    InvalidRequest,
    ContextLimit,
    ProviderError,
    Cancelled,
    Config,
    IncompleteResponse,
    EmptyResponse,
}

impl From<NetErrorCategory> for FfiNetErrorCategory {
    fn from(v: NetErrorCategory) -> Self {
        match v {
            NetErrorCategory::Network => Self::Network,
            NetErrorCategory::Timeout => Self::Timeout,
            NetErrorCategory::Auth => Self::Auth,
            NetErrorCategory::RateLimit => Self::RateLimit,
            NetErrorCategory::Quota => Self::Quota,
            NetErrorCategory::InvalidRequest => Self::InvalidRequest,
            NetErrorCategory::ContextLimit => Self::ContextLimit,
            NetErrorCategory::ProviderError => Self::ProviderError,
            NetErrorCategory::Cancelled => Self::Cancelled,
            NetErrorCategory::Config => Self::Config,
            NetErrorCategory::IncompleteResponse => Self::IncompleteResponse,
            NetErrorCategory::EmptyResponse => Self::EmptyResponse,
        }
    }
}

#[derive(Debug, Clone)]
pub struct FfiNetError {
    pub category: FfiNetErrorCategory,
    pub message: String,
    pub retryable: bool,
    pub retry_after_ms: Option<u64>,
    pub zero_byte_connect: bool,
}

impl From<NetError> for FfiNetError {
    fn from(e: NetError) -> Self {
        Self {
            category: e.category.into(),
            message: e.message,
            retryable: e.retryable,
            retry_after_ms: e.retry_after_ms,
            zero_byte_connect: e.zero_byte_connect,
        }
    }
}

#[derive(Debug, Clone)]
pub struct FfiHeaderEntry {
    pub name: String,
    pub value: String,
}

#[derive(Debug, Clone)]
pub struct FfiProxyConfig {
    pub mode: FfiProxyMode,
    pub host: Option<String>,
    pub port: Option<u16>,
    pub username: Option<String>,
    pub password: Option<String>,
}

impl From<FfiProxyConfig> for ProxyConfig {
    fn from(c: FfiProxyConfig) -> Self {
        Self {
            mode: c.mode.into(),
            host: c.host,
            port: c.port,
            username: c.username.map(Zeroizing::new),
            password: c.password.map(Zeroizing::new),
        }
    }
}

#[derive(Debug, Clone)]
pub struct FfiHttpRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<FfiHeaderEntry>,
    pub body: Vec<u8>,
    pub proxy: FfiProxyConfig,
    pub connect_timeout_ms: u64,
    pub first_byte_timeout_ms: u64,
    pub chunk_idle_timeout_ms: u64,
    pub hedge_1_ms: Option<u64>,
    pub hedge_2_ms: Option<u64>,
}

impl From<FfiHttpRequest> for HttpRequestSpec {
    fn from(r: FfiHttpRequest) -> Self {
        let mut hedging = HedgingConfig::default();
        if let Some(h1) = r.hedge_1_ms {
            hedging.hedge_1_delay = Duration::from_millis(h1);
        }
        if let Some(h2) = r.hedge_2_ms {
            hedging.hedge_2_delay = Duration::from_millis(h2);
        }
        Self {
            method: r.method,
            url: r.url,
            headers: r.headers.into_iter().map(|h| (h.name, h.value)).collect(),
            body: r.body,
            proxy: r.proxy.into(),
            timeouts: TimeoutConfig {
                connect: Duration::from_millis(r.connect_timeout_ms.max(500)),
                first_byte: Duration::from_millis(r.first_byte_timeout_ms.max(500)),
                chunk_idle: Duration::from_millis(r.chunk_idle_timeout_ms.max(500)),
                total: None,
            },
            hedging,
        }
    }
}

#[derive(Debug, Clone)]
pub struct FfiHttpResponse {
    pub status: u16,
    pub headers: Vec<FfiHeaderEntry>,
    pub body: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct FfiHttpResult {
    pub response: Option<FfiHttpResponse>,
    pub error: Option<FfiNetError>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiPartKind {
    Text,
    Reasoning,
    ToolCall,
    Provider,
}

impl From<PartKind> for FfiPartKind {
    fn from(k: PartKind) -> Self {
        match k {
            PartKind::Text => Self::Text,
            PartKind::Reasoning => Self::Reasoning,
            PartKind::ToolCall => Self::ToolCall,
            PartKind::Provider => Self::Provider,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiProtoEventKind {
    PartStart,
    TextDelta,
    ReasoningDelta,
    ToolCallDelta,
    ProviderDelta,
    PartEnd,
    Usage,
    ResponseEnd,
    ResponseError,
    ResponseModel,
}

#[derive(Debug, Clone)]
pub struct FfiTokenUsage {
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
    /// Bitmask of derived fields (`1 << UsageField as u8`).
    pub derived_mask: u32,
    /// Bitmask of reported fields (`1 << UsageField as u8`).
    pub reported_mask: u32,
    /// Bitmask of invalid fields (`1 << UsageField as u8`).
    pub invalid_mask: u32,
}

impl From<TokenUsageData> for FfiTokenUsage {
    fn from(u: TokenUsageData) -> Self {
        let mut derived_mask = 0u32;
        let mut reported_mask = 0u32;
        for (field, src) in &u.sources {
            let bit = 1u32 << (*field as u8);
            match src {
                UsageSource::Reported => reported_mask |= bit,
                UsageSource::Derived => derived_mask |= bit,
            }
        }
        let mut invalid_mask = 0u32;
        for field in &u.invalid_fields {
            invalid_mask |= 1u32 << (*field as u8);
        }
        let _ = UsageField::TotalTokens;
        Self {
            prompt_tokens: u.prompt_tokens,
            uncached_input_tokens: u.uncached_input_tokens,
            cache_read_tokens: u.cache_read_tokens,
            cache_write_tokens: u.cache_write_tokens,
            cache_write_1h_tokens: u.cache_write_1h_tokens,
            cache_write_30m_tokens: u.cache_write_30m_tokens,
            cache_write_12h_tokens: u.cache_write_12h_tokens,
            output_tokens: u.output_tokens,
            reasoning_tokens: u.reasoning_tokens,
            total_tokens: u.total_tokens,
            derived_mask,
            reported_mask,
            invalid_mask,
        }
    }
}

#[derive(Debug, Clone)]
pub struct FfiProtoEvent {
    pub kind: FfiProtoEventKind,
    pub part_id: String,
    pub part_kind: FfiPartKind,
    pub text: String,
    pub call_id: Option<String>,
    pub tool_name: Option<String>,
    pub arguments_fragment: Option<String>,
    pub provider_data_json: Option<String>,
    pub usage: Option<FfiTokenUsage>,
    pub has_visible_content: bool,
    pub complete: bool,
    pub truncated: bool,
    pub error: Option<FfiNetError>,
}

impl From<ProtoEvent> for FfiProtoEvent {
    fn from(ev: ProtoEvent) -> Self {
        let mut base = Self {
            kind: FfiProtoEventKind::ResponseModel,
            part_id: String::new(),
            part_kind: FfiPartKind::Text,
            text: String::new(),
            call_id: None,
            tool_name: None,
            arguments_fragment: None,
            provider_data_json: None,
            usage: None,
            has_visible_content: false,
            complete: false,
            truncated: false,
            error: None,
        };
        match ev {
            ProtoEvent::PartStart { part_id, kind } => {
                base.kind = FfiProtoEventKind::PartStart;
                base.part_id = part_id;
                base.part_kind = kind.into();
            }
            ProtoEvent::TextDelta { part_id, text } => {
                base.kind = FfiProtoEventKind::TextDelta;
                base.part_id = part_id;
                base.text = text;
            }
            ProtoEvent::ReasoningDelta { part_id, text } => {
                base.kind = FfiProtoEventKind::ReasoningDelta;
                base.part_id = part_id;
                base.text = text;
            }
            ProtoEvent::ToolCallDelta {
                part_id,
                call_id,
                tool_name,
                arguments_fragment,
                provider_data,
            } => {
                base.kind = FfiProtoEventKind::ToolCallDelta;
                base.part_id = part_id;
                base.call_id = call_id;
                base.tool_name = tool_name;
                base.arguments_fragment = arguments_fragment;
                base.provider_data_json = provider_data
                    .and_then(|m| serde_json::to_string(&m).ok());
            }
            ProtoEvent::ProviderDelta {
                part_id,
                protocol,
                data,
            } => {
                base.kind = FfiProtoEventKind::ProviderDelta;
                base.part_id = part_id;
                base.part_kind = FfiPartKind::Provider;
                base.text = protocol;
                base.provider_data_json = serde_json::to_string(&data).ok();
            }
            ProtoEvent::PartEnd { part_id, part } => {
                base.kind = FfiProtoEventKind::PartEnd;
                base.part_id = part_id;
                match part {
                    CompletedPart::Text { text, provider_data, .. } => {
                        base.provider_data_json = provider_data
                            .and_then(|m| serde_json::to_string(&m).ok());
                        base.part_kind = FfiPartKind::Text;
                        base.text = text;
                    }
                    CompletedPart::Reasoning {
                        public_text,
                        provider_data,
                        ..
                    } => {
                        base.part_kind = FfiPartKind::Reasoning;
                        base.text = public_text;
                        base.provider_data_json = provider_data
                            .and_then(|m| serde_json::to_string(&m).ok());
                    }
                    CompletedPart::ToolCall {
                        tool_call_id,
                        provider_data,
                    } => {
                        base.part_kind = FfiPartKind::ToolCall;
                        base.call_id = Some(tool_call_id);
                        base.provider_data_json = provider_data
                            .and_then(|m| serde_json::to_string(&m).ok());
                    }
                    CompletedPart::Provider { protocol, data, .. } => {
                        base.part_kind = FfiPartKind::Provider;
                        base.text = protocol;
                        base.provider_data_json = serde_json::to_string(&data).ok();
                    }
                }
            }
            ProtoEvent::Usage(u) => {
                base.kind = FfiProtoEventKind::Usage;
                base.usage = Some(u.into());
            }
            ProtoEvent::ResponseEnd {
                cache_comparison,
                has_visible_content,
                complete,
                truncated,
            } => {
                base.kind = FfiProtoEventKind::ResponseEnd;
                base.provider_data_json = cache_comparison
                    .and_then(|m| serde_json::to_string(&m).ok());
                base.has_visible_content = has_visible_content;
                base.complete = complete;
                base.truncated = truncated;
            }
            ProtoEvent::ResponseError(err) => {
                base.kind = FfiProtoEventKind::ResponseError;
                base.error = Some(err.into());
            }
            ProtoEvent::ResponseModel(model) => {
                base.kind = FfiProtoEventKind::ResponseModel;
                base.text = model;
            }
        }
        base
    }
}

#[derive(Debug, Clone)]
pub struct FfiTurnFrameBatch {
    pub events: Vec<FfiProtoEvent>,
    pub is_terminal: bool,
    pub transport_error: Option<FfiNetError>,
}

#[derive(Debug, Clone)]
pub struct FfiPoolStats {
    pub pool_generation: u64,
    pub cached_pools: u64,
    pub total_requests: u64,
    pub total_dials: u64,
    pub hedged_wins: u64,
    pub evictions: u64,
}

impl From<PoolStats> for FfiPoolStats {
    fn from(s: PoolStats) -> Self {
        Self {
            pool_generation: s.pool_generation,
            cached_pools: s.cached_pools,
            total_requests: s.total_requests,
            total_dials: s.total_dials,
            hedged_wins: s.hedged_wins,
            evictions: s.evictions,
        }
    }
}

/// Starts a coalesced Rust `net -> SSE -> proto` streaming chat request.
pub async fn net_stream_chat(
    stream_id: u64,
    protocol: FfiApiProtocol,
    request: FfiHttpRequest,
    coalesce_ms: u64,
    sink: StreamSink<FfiTurnFrameBatch>,
) {
    let spec: HttpRequestSpec = request.into();
    let proto: ApiProtocol = protocol.into();
    let window = Duration::from_millis(coalesce_ms);
    let result = run_chat_stream(Some(stream_id), proto, spec, window, |batch| {
        let ffi_batch = FfiTurnFrameBatch {
            events: batch.events.into_iter().map(Into::into).collect(),
            is_terminal: batch.is_terminal,
            transport_error: None,
        };
        sink.add(ffi_batch).is_ok()
    })
    .await;

    if let Err(err) = result {
        let _ = sink.add(FfiTurnFrameBatch {
            events: Vec::new(),
            is_terminal: true,
            transport_error: Some(err.into()),
        });
    }
}

/// Performs a complete buffered HTTP request using the global HTTP/2 hedged pool.
pub async fn net_http_request(stream_id: u64, request: FfiHttpRequest) -> FfiHttpResult {
    let spec: HttpRequestSpec = request.into();
    let (sid, cancel) = register_stream(if stream_id > 0 { Some(stream_id) } else { None });
    let res = global_pool().send_buffered(&spec, &cancel).await;
    unregister_stream(sid);
    match res {
        Ok(resp) => FfiHttpResult {
            response: Some(FfiHttpResponse {
                status: resp.status,
                headers: resp
                    .headers
                    .into_iter()
                    .map(|(name, value)| FfiHeaderEntry { name, value })
                    .collect(),
                body: resp.body,
            }),
            error: None,
        },
        Err(err) => FfiHttpResult {
            response: None,
            error: Some(err.into()),
        },
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn net_cancel_stream(stream_id: u64) -> bool {
    cancel_stream(stream_id)
}

#[flutter_rust_bridge::frb(sync)]
pub fn net_on_network_changed() {
    global_pool().on_network_changed();
}

#[flutter_rust_bridge::frb(sync)]
pub fn net_set_system_proxy(host: Option<String>, port: Option<u16>, exclusions: Vec<String>) {
    set_system_proxy(host, port, exclusions);
}

#[flutter_rust_bridge::frb(sync)]
pub fn net_pool_stats() -> FfiPoolStats {
    global_pool().stats().into()
}

/// Offline helper to decode raw SSE bytes through Rust `SseLineDecoder + ProtocolStreamDecoder`
/// for cross-language Golden Fixture parity verification.
#[flutter_rust_bridge::frb(sync)]
pub fn net_decode_sse_bytes(protocol: FfiApiProtocol, bytes: Vec<u8>) -> FfiTurnFrameBatch {
    let mut sse = phase_net::sse::SseLineDecoder::new();
    let mut decoder = phase_net::proto::create_decoder(protocol.into());
    let mut events = Vec::new();
    for frame in sse.push_bytes(&bytes) {
        events.extend(decoder.parse(&frame));
        if decoder.is_done() {
            break;
        }
    }
    if !decoder.is_done() {
        match sse.finish() {
            Ok(trailing) => {
                for frame in trailing {
                    events.extend(decoder.parse(&frame));
                    if decoder.is_done() {
                        break;
                    }
                }
                if !decoder.is_done() {
                    events.extend(decoder.finish());
                }
            }
            Err(err) => {
                return FfiTurnFrameBatch {
                    events: events.into_iter().map(Into::into).collect(),
                    is_terminal: true,
                    transport_error: Some(err.into()),
                };
            }
        }
    }
    FfiTurnFrameBatch {
        events: events.into_iter().map(Into::into).collect(),
        is_terminal: true,
        transport_error: None,
    }
}
