use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use http_body_util::BodyExt;
use tokio_util::sync::CancellationToken;

use crate::error::{NetError, NetErrorCategory};
use crate::pool::{format_timeout_duration, global_pool, read_http_error, HttpRequestSpec};
use crate::proto::{create_decoder, ApiProtocol, ProtoEvent};
use crate::sse::SseLineDecoder;

static NEXT_STREAM_ID: AtomicU64 = AtomicU64::new(1);
static ACTIVE_STREAMS: OnceLock<Mutex<HashMap<u64, CancellationToken>>> = OnceLock::new();

fn active_streams() -> &'static Mutex<HashMap<u64, CancellationToken>> {
    ACTIVE_STREAMS.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Allocates a new cancellation token registered under `stream_id`.
pub fn register_stream(explicit_id: Option<u64>) -> (u64, CancellationToken) {
    let id = explicit_id
        .filter(|&v| v > 0)
        .unwrap_or_else(|| NEXT_STREAM_ID.fetch_add(1, Ordering::Relaxed));
    let token = CancellationToken::new();
    if let Ok(mut guard) = active_streams().lock() {
        guard.insert(id, token.clone());
    }
    (id, token)
}

/// Immediately cancels an active stream or request by ID.
pub fn cancel_stream(stream_id: u64) -> bool {
    if let Ok(mut guard) = active_streams().lock() {
        if let Some(token) = guard.remove(&stream_id) {
            token.cancel();
            return true;
        }
    }
    false
}

pub fn unregister_stream(stream_id: u64) {
    if let Ok(mut guard) = active_streams().lock() {
        guard.remove(&stream_id);
    }
}

/// Coalesced frame batch emitted from the direct Rust `net -> proto` streaming pipeline.
#[derive(Debug, Clone)]
pub struct TurnFrameBatch {
    pub events: Vec<ProtoEvent>,
    /// True when the batch terminates the stream cleanly or via in-band error.
    pub is_terminal: bool,
}

/// Runs an end-to-end streaming chat request directly inside Rust:
/// `GlobalNetPool -> SSE Decoder -> Protocol Decoder -> 16ms Coalesced TurnFrameBatch`.
///
/// Coalesces consecutive `TextDelta` / `ReasoningDelta` / `ToolCallDelta` chunks targeting
/// the same `part_id` within a 16ms frame window, flushing immediately on lifecycle boundaries
/// (`PartStart`, `PartEnd`, `Usage`, `ResponseEnd`, `ResponseError`, `ResponseModel`) or once
/// `coalesce_window` elapses.
pub async fn run_chat_stream<F>(
    stream_id: Option<u64>,
    protocol: ApiProtocol,
    mut spec: HttpRequestSpec,
    coalesce_window: Duration,
    mut on_batch: F,
) -> Result<(), NetError>
where
    F: FnMut(TurnFrameBatch) -> bool,
{
    // Prevent intermediate proxies from gzip-buffering SSE frames.
    if !spec
        .headers
        .iter()
        .any(|(k, _)| k.eq_ignore_ascii_case("accept-encoding"))
    {
        spec.headers
            .push(("Accept-Encoding".to_string(), "identity".to_string()));
    }
    if !spec
        .headers
        .iter()
        .any(|(k, _)| k.eq_ignore_ascii_case("accept"))
    {
        spec.headers
            .push(("Accept".to_string(), "text/event-stream".to_string()));
    }

    let (sid, cancel) = register_stream(stream_id);
    struct StreamGuard(u64);
    impl Drop for StreamGuard {
        fn drop(&mut self) {
            unregister_stream(self.0);
        }
    }
    let _guard = StreamGuard(sid);

    let first_byte_started = Instant::now();
    let (status, headers, mut body) = global_pool().send_streaming(&spec, &cancel).await?;
    if !(200..300).contains(&status) {
        return Err(read_http_error(status, &headers, body, &cancel).await);
    }

    let mut sse = SseLineDecoder::new();
    let mut decoder = create_decoder(protocol);
    let mut pending: Vec<ProtoEvent> = Vec::new();
    let mut last_flush = Instant::now();
    let mut received_any_bytes = false;
    let mut received_first_token = false;

    let flush_pending = |pending: &mut Vec<ProtoEvent>,
                         is_terminal: bool,
                         last_flush: &mut Instant,
                         on_batch: &mut F|
     -> bool {
        if pending.is_empty() && !is_terminal {
            return true;
        }
        let batch = TurnFrameBatch {
            events: std::mem::take(pending),
            is_terminal,
        };
        *last_flush = Instant::now();
        on_batch(batch)
    };

    loop {
        if decoder.is_done() {
            break;
        }
        // 首个内容/思考/工具事件到达前沿用 first_byte 剩余预算，避免服务端先吐 HTTP 200 头或
        // 心跳/会话元事件后再长时间思考时被较短的 chunk_idle 提前掐断，也确保更短的自定义首字超时生效。
        let frame_timeout = if received_first_token {
            spec.timeouts.chunk_idle
        } else {
            match spec
                .timeouts
                .first_byte
                .checked_sub(first_byte_started.elapsed())
            {
                Some(remaining) if !remaining.is_zero() => remaining,
                _ if !received_any_bytes => Duration::from_millis(50),
                _ => {
                    return Err(NetError::new(
                        NetErrorCategory::Timeout,
                        format!(
                            "等待首字响应超时（{}）",
                            format_timeout_duration(spec.timeouts.first_byte),
                        ),
                    ));
                }
            }
        };
        let next_frame = tokio::select! {
            biased;
            _ = cancel.cancelled() => {
                return Err(NetError::new(NetErrorCategory::Cancelled, "请求已取消").with_retryable(false));
            }
            res = tokio::time::timeout(frame_timeout, body.frame()) => {
                match res {
                    Ok(Some(Ok(frame))) => frame,
                    Ok(Some(Err(e))) => {
                        return Err(NetError::new(
                            NetErrorCategory::Network,
                            format!("流式读取中断: {e}"),
                        )
                        .with_zero_byte_connect(!received_any_bytes));
                    }
                    Ok(None) => break,
                    Err(_) => {
                        let msg = if received_first_token {
                            format!(
                                "流式响应空闲超时（{}）",
                                format_timeout_duration(spec.timeouts.chunk_idle),
                            )
                        } else if received_any_bytes {
                            format!(
                                "等待首字响应超时（{}）",
                                format_timeout_duration(spec.timeouts.first_byte),
                            )
                        } else {
                            format!(
                                "等待首字节响应超时（{}）",
                                format_timeout_duration(spec.timeouts.first_byte),
                            )
                        };
                        return Err(NetError::new(
                            NetErrorCategory::Timeout,
                            msg,
                        )
                        .with_zero_byte_connect(!received_any_bytes));
                    }
                }
            }
        };

        let Ok(data) = next_frame.into_data() else {
            continue;
        };
        if !data.is_empty() {
            received_any_bytes = true;
        }

        let frames = sse.push_bytes(&data);
        let mut saw_boundary = false;
        for frame in frames {
            let events = decoder.parse(&frame);
            for ev in events {
                if !received_first_token && is_first_token_event(&ev) {
                    received_first_token = true;
                }
                if is_boundary_event(&ev) {
                    saw_boundary = true;
                }
                push_coalesced(&mut pending, ev);
            }
            if decoder.is_done() {
                saw_boundary = true;
                break;
            }
        }

        if !pending.is_empty()
            && (saw_boundary
                || coalesce_window.is_zero()
                || last_flush.elapsed() >= coalesce_window)
        {
            if !flush_pending(&mut pending, decoder.is_done(), &mut last_flush, &mut on_batch) {
                cancel.cancel();
                return Ok(());
            }
        }
    }

    if !decoder.is_done() {
        let trailing_frames = sse.finish()?;
        for frame in trailing_frames {
            for ev in decoder.parse(&frame) {
                push_coalesced(&mut pending, ev);
            }
            if decoder.is_done() {
                break;
            }
        }
        if !decoder.is_done() {
            for ev in decoder.finish() {
                push_coalesced(&mut pending, ev);
            }
        }
    }

    if !pending.is_empty() {
        let _ = flush_pending(&mut pending, true, &mut last_flush, &mut on_batch);
    }
    Ok(())
}

fn is_first_token_event(ev: &ProtoEvent) -> bool {
    matches!(
        ev,
        ProtoEvent::PartStart { .. }
            | ProtoEvent::TextDelta { .. }
            | ProtoEvent::ReasoningDelta { .. }
            | ProtoEvent::ToolCallDelta { .. }
            | ProtoEvent::ProviderDelta { .. }
            | ProtoEvent::PartEnd { .. }
            | ProtoEvent::ResponseEnd { .. }
            | ProtoEvent::ResponseError(_)
    )
}

fn is_boundary_event(ev: &ProtoEvent) -> bool {
    matches!(
        ev,
        ProtoEvent::PartStart { .. }
            | ProtoEvent::PartEnd { .. }
            | ProtoEvent::Usage(_)
            | ProtoEvent::ResponseEnd { .. }
            | ProtoEvent::ResponseError(_)
            | ProtoEvent::ResponseModel(_)
    )
}

/// Coalesces consecutive text/reasoning/tool-argument deltas on the same `part_id`.
pub fn push_coalesced(pending: &mut Vec<ProtoEvent>, ev: ProtoEvent) {
    match (pending.last_mut(), &ev) {
        (
            Some(ProtoEvent::TextDelta {
                part_id: prev_id,
                text: prev_text,
            }),
            ProtoEvent::TextDelta { part_id, text },
        ) if prev_id == part_id => {
            prev_text.push_str(text);
            return;
        }
        (
            Some(ProtoEvent::ReasoningDelta {
                part_id: prev_id,
                text: prev_text,
            }),
            ProtoEvent::ReasoningDelta { part_id, text },
        ) if prev_id == part_id => {
            prev_text.push_str(text);
            return;
        }
        (
            Some(ProtoEvent::ToolCallDelta {
                part_id: prev_id,
                call_id: prev_cid,
                tool_name: prev_name,
                arguments_fragment: prev_args,
                provider_data: prev_pd,
            }),
            ProtoEvent::ToolCallDelta {
                part_id,
                call_id,
                tool_name,
                arguments_fragment,
                provider_data,
            },
        ) if prev_id == part_id
            && call_id.is_none()
            && tool_name.is_none()
            && provider_data.is_none()
            && prev_cid.is_none()
            && prev_name.is_none()
            && prev_pd.is_none() =>
        {
            if let Some(frag) = arguments_fragment {
                prev_args.get_or_insert_with(String::new).push_str(frag);
            }
            return;
        }
        (
            Some(ProtoEvent::ProviderDelta {
                part_id: prev_id,
                protocol: prev_proto,
                data: prev_data,
            }),
            ProtoEvent::ProviderDelta {
                part_id,
                protocol,
                data,
            },
        ) if prev_id == part_id => {
            *prev_proto = protocol.clone();
            *prev_data = data.clone();
            return;
        }
        _ => {}
    }
    pending.push(ev);
}
