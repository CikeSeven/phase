use std::time::{Duration, SystemTime};

use http::HeaderMap;
use serde_json::Value;

/// Business error classification matching Dart `ProviderErrorCategory` 1:1.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum NetErrorCategory {
    Network = 0,
    Timeout = 1,
    Auth = 2,
    RateLimit = 3,
    Quota = 4,
    InvalidRequest = 5,
    ContextLimit = 6,
    ProviderError = 7,
    Cancelled = 8,
    Config = 9,
    IncompleteResponse = 10,
    EmptyResponse = 11,
}

impl NetErrorCategory {
    pub fn default_retryable(self) -> bool {
        matches!(
            self,
            Self::Network
                | Self::Timeout
                | Self::RateLimit
                | Self::ProviderError
                | Self::IncompleteResponse
                | Self::EmptyResponse
        )
    }
}

/// Typed transport or protocol error returned from `phase-net`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NetError {
    pub category: NetErrorCategory,
    pub message: String,
    pub retryable: bool,
    pub retry_after_ms: Option<u64>,
    /// True when the error happened before receiving any response byte from upstream,
    /// allowing the Dart runner to execute a 500ms silent fast-retry without user jitter.
    pub zero_byte_connect: bool,
}

impl std::fmt::Display for NetError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "NetError({:?}): {}", self.category, self.message)
    }
}

impl std::error::Error for NetError {}

impl NetError {
    pub fn new(category: NetErrorCategory, message: impl Into<String>) -> Self {
        Self {
            category,
            message: message.into(),
            retryable: category.default_retryable(),
            retry_after_ms: None,
            zero_byte_connect: false,
        }
    }

    pub fn with_retryable(mut self, retryable: bool) -> Self {
        self.retryable = retryable;
        self
    }

    pub fn with_retry_after_ms(mut self, retry_after_ms: Option<u64>) -> Self {
        self.retry_after_ms = retry_after_ms;
        self
    }

    pub fn with_zero_byte_connect(mut self, zero_byte: bool) -> Self {
        self.zero_byte_connect = zero_byte;
        self
    }
}

/// Maps HTTP status code + body + headers to [NetError] with exact parity to Dart
/// `mapHttpResponseError` in `lib/providers/dio_failure_mapper.dart`.
pub fn map_http_response_error(
    status_code: u16,
    body: Option<&str>,
    headers: Option<&HeaderMap>,
) -> NetError {
    let parsed_body = body.and_then(|s| serde_json::from_str::<Value>(s).ok());
    let err_obj = parsed_body.as_ref().and_then(protocol_error_object);
    let category = err_obj
        .and_then(category_for_protocol_error)
        .or_else(|| category_for_status(status_code))
        .unwrap_or(NetErrorCategory::ProviderError);
    let message = err_obj
        .and_then(protocol_error_message)
        .or_else(|| body.and_then(plain_error_message))
        .unwrap_or_else(|| format!("HTTP {status_code}"));
    let retryable = if category == NetErrorCategory::ProviderError {
        status_code >= 500 || err_obj.map(is_known_server_error).unwrap_or(false)
    } else {
        category.default_retryable()
    };
    NetError {
        category,
        message: redact_inline_tokens(&message),
        retryable,
        retry_after_ms: headers.and_then(|h| parse_retry_after_ms(h, SystemTime::now())),
        zero_byte_connect: false,
    }
}

/// Maps an in-band SSE error object (`{"error": ...}` or direct JSON string/object)
/// with exact parity to Dart `mapProtocolError`.
pub fn map_protocol_error(value: &Value) -> NetError {
    let err_obj = protocol_error_object(value);
    let category = err_obj
        .and_then(category_for_protocol_error)
        .unwrap_or(NetErrorCategory::ProviderError);
    let message = err_obj
        .and_then(protocol_error_message)
        .or_else(|| {
            value
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToString::to_string)
        })
        .unwrap_or_else(|| "协议返回错误事件".to_string());
    let retryable = if err_obj.map(is_known_server_error).unwrap_or(false) {
        true
    } else {
        category.default_retryable()
    };
    NetError {
        category,
        message: redact_inline_tokens(&message),
        retryable,
        retry_after_ms: None,
        zero_byte_connect: false,
    }
}

pub fn map_protocol_error_str(raw: &str) -> NetError {
    match serde_json::from_str::<Value>(raw) {
        Ok(val) => map_protocol_error(&val),
        Err(_) => {
            let trimmed = raw.trim();
            let msg = if trimmed.is_empty() {
                "协议返回错误事件".to_string()
            } else {
                redact_inline_tokens(trimmed)
            };
            NetError::new(NetErrorCategory::ProviderError, msg)
        }
    }
}

pub fn protocol_error_object(value: &Value) -> Option<&serde_json::Map<String, Value>> {
    let map = value.as_object()?;
    if let Some(nested) = map.get("error").and_then(Value::as_object) {
        return Some(nested);
    }
    Some(map)
}

pub fn protocol_error_message(error: &serde_json::Map<String, Value>) -> Option<String> {
    if let Some(msg) = error.get("message").and_then(Value::as_str) {
        let trimmed = msg.trim();
        if !trimmed.is_empty() {
            return Some(trimmed.to_string());
        }
    }
    if let Some(msg) = error.get("error").and_then(Value::as_str) {
        let trimmed = msg.trim();
        if !trimmed.is_empty() {
            return Some(trimmed.to_string());
        }
    }
    None
}

fn plain_error_message(body: &str) -> Option<String> {
    let trimmed = body.trim();
    if trimmed.is_empty() {
        return None;
    }
    match serde_json::from_str::<Value>(trimmed) {
        Ok(Value::String(s)) => {
            let s = s.trim();
            if s.is_empty() {
                None
            } else {
                Some(s.to_string())
            }
        }
        Ok(_) => None,
        Err(_) => Some(trimmed.to_string()),
    }
}

/// Exact 27-key protocol error mapping matching Dart `_categoryByErrorField`.
pub fn category_for_protocol_error(
    error: &serde_json::Map<String, Value>,
) -> Option<NetErrorCategory> {
    const FIELDS: [&str; 4] = ["code", "type", "status", "reason"];
    // Explicit account quota exhaustion takes precedence over generic rate_limit_error.
    if FIELDS
        .iter()
        .any(|f| error.get(*f).and_then(Value::as_str) == Some("insufficient_quota"))
    {
        return Some(NetErrorCategory::Quota);
    }
    for field in FIELDS {
        if let Some(val) = error.get(field).and_then(Value::as_str) {
            if let Some(cat) = map_error_code(val) {
                return Some(cat);
            }
        }
    }
    None
}

fn map_error_code(code: &str) -> Option<NetErrorCategory> {
    Some(match code {
        // Auth & permission
        "authentication_error"
        | "invalid_api_key"
        | "permission_error"
        | "permission_denied"
        | "UNAUTHENTICATED"
        | "PERMISSION_DENIED"
        | "API_KEY_INVALID" => NetErrorCategory::Auth,
        // Rate limit & quota
        "rate_limit_error" | "rate_limit_exceeded" | "RESOURCE_EXHAUSTED" => {
            NetErrorCategory::RateLimit
        }
        "insufficient_quota" => NetErrorCategory::Quota,
        // Context limit
        "context_length_exceeded" | "CONTEXT_LENGTH_EXCEEDED" | "request_too_large" => {
            NetErrorCategory::ContextLimit
        }
        // Invalid request
        "invalid_request_error"
        | "invalid_request"
        | "invalid_prompt"
        | "not_found_error"
        | "invalid_argument"
        | "INVALID_ARGUMENT"
        | "NOT_FOUND"
        | "FAILED_PRECONDITION" => NetErrorCategory::InvalidRequest,
        // Provider server error
        "api_error"
        | "server_error"
        | "overloaded_error"
        | "internal_error"
        | "INTERNAL"
        | "UNAVAILABLE" => NetErrorCategory::ProviderError,
        // Timeout
        "DEADLINE_EXCEEDED" => NetErrorCategory::Timeout,
        _ => return None,
    })
}

fn is_known_server_error(error: &serde_json::Map<String, Value>) -> bool {
    category_for_protocol_error(error) == Some(NetErrorCategory::ProviderError)
}

pub fn category_for_status(status_code: u16) -> Option<NetErrorCategory> {
    match status_code {
        401 | 403 => Some(NetErrorCategory::Auth),
        408 => Some(NetErrorCategory::Timeout),
        413 => Some(NetErrorCategory::ContextLimit),
        429 => Some(NetErrorCategory::RateLimit),
        400..=499 => Some(NetErrorCategory::InvalidRequest),
        500..=599 => Some(NetErrorCategory::ProviderError),
        _ => None,
    }
}

/// Parses HTTP `Retry-After` header (numeric seconds capped at 86400s, or HTTP-date).
pub fn parse_retry_after_ms(headers: &HeaderMap, now: SystemTime) -> Option<u64> {
    let raw = headers
        .get(http::header::RETRY_AFTER)
        .and_then(|v| v.to_str().ok())?
        .trim();
    if raw.is_empty() {
        return None;
    }
    if let Ok(seconds) = raw.parse::<f64>() {
        if !seconds.is_finite() || seconds < 0.0 {
            return None;
        }
        if seconds > 86_400.0 {
            return Some(86_400_000);
        }
        return Some((seconds * 1000.0).ceil() as u64);
    }
    if let Ok(target) = httpdate::parse_http_date(raw) {
        let delay = target.duration_since(now).unwrap_or(Duration::ZERO);
        return Some(delay.as_millis().min(86_400_000) as u64);
    }
    None
}

/// Scrubs inline `Bearer ...` / `Basic ...` tokens before surfacing transport errors.
pub fn redact_inline_tokens(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let bytes = input.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let rest = &input[i..];
        let prefix = if rest.len() >= 7 && rest[..7].eq_ignore_ascii_case("bearer ") {
            Some((&rest[..6], 7))
        } else if rest.len() >= 6 && rest[..6].eq_ignore_ascii_case("basic ") {
            Some((&rest[..5], 6))
        } else {
            None
        };
        if let Some((scheme, skip)) = prefix {
            let at_boundary = i == 0 || !bytes[i - 1].is_ascii_alphanumeric();
            if at_boundary {
                let mut end = i + skip;
                while end < bytes.len() {
                    let b = bytes[end];
                    if b.is_ascii_alphanumeric()
                        || matches!(b, b'.' | b'_' | b'~' | b'+' | b'/' | b'=' | b'-')
                    {
                        end += 1;
                    } else {
                        break;
                    }
                }
                if end > i + skip {
                    out.push_str(scheme);
                    out.push_str(" [redacted]");
                    i = end;
                    continue;
                }
            }
        }
        let ch = rest.chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_protocol_error_fields_with_quota_precedence() {
        let body = r#"{"error":{"type":"rate_limit_error","code":"insufficient_quota","message":"quota gone"}}"#;
        let err = map_http_response_error(429, Some(body), None);
        assert_eq!(err.category, NetErrorCategory::Quota);
        assert_eq!(err.message, "quota gone");
        assert!(!err.retryable);
    }

    #[test]
    fn parses_retry_after_seconds_and_caps_at_day() {
        let mut h = HeaderMap::new();
        h.insert(http::header::RETRY_AFTER, "2.5".parse().unwrap());
        assert_eq!(parse_retry_after_ms(&h, SystemTime::now()), Some(2500));

        h.insert(http::header::RETRY_AFTER, "999999999".parse().unwrap());
        assert_eq!(
            parse_retry_after_ms(&h, SystemTime::now()),
            Some(86_400_000)
        );
    }

    #[test]
    fn redacts_bearer_and_basic_tokens() {
        let s = "upstream failed with Bearer sk-secret12345 and Basic dXNlcjpwYXNz";
        assert_eq!(
            redact_inline_tokens(s),
            "upstream failed with Bearer [redacted] and Basic [redacted]"
        );
    }
}
