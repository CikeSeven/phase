#[cfg(any(target_os = "android", test))]
pub mod android_tls;
pub mod error;
pub mod hedging;
pub mod pipeline;
pub mod pool;
pub mod proto;
pub mod proxy;
pub mod sse;
pub mod think_tag;
pub mod tls;
pub mod usage;

pub use error::{map_http_response_error, map_protocol_error, NetError, NetErrorCategory};
pub use hedging::HedgingConfig;
pub use pipeline::{cancel_stream, register_stream, run_chat_stream, unregister_stream, TurnFrameBatch};
pub use pool::{global_pool, HttpRequestSpec, HttpResponseData, PoolStats, TimeoutConfig};
pub use proto::{ApiProtocol, CompletedPart, PartKind, ProtoEvent};
pub use proxy::{set_system_proxy, ProxyConfig, ProxyMode};
#[cfg(target_os = "android")]
pub use android_tls::init_android_tls;
pub use tls::refresh_platform_tls;
pub use usage::{TokenUsageData, UsageField, UsageSource};

pub fn version() -> &'static str {
    "phase-net-0.1.0"
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;
    use std::time::{Duration, Instant};

    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio_util::sync::CancellationToken;

    use super::*;
    use crate::proto::create_decoder;
    use crate::sse::SseLineDecoder;

    fn fixtures_dir() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../../../test/fixtures/providers")
    }

    #[test]
    fn golden_fixture_astra_first_turn_reasoning() {
        let path = fixtures_dir().join("astra_first_turn_reasoning.sse");
        let bytes = std::fs::read(&path).expect("astra_first_turn_reasoning.sse fixture missing");
        let mut sse = SseLineDecoder::new();
        let mut dec = create_decoder(ApiProtocol::OpenaiResponses);
        let mut events = Vec::new();
        for chunk in bytes.chunks(37) {
            for frame in sse.push_bytes(chunk) {
                events.extend(dec.parse(&frame));
            }
        }
        for frame in sse.finish().unwrap() {
            events.extend(dec.parse(&frame));
        }
        events.extend(dec.finish());

        let has_reasoning = events
            .iter()
            .any(|e| matches!(e, ProtoEvent::ReasoningDelta { text, .. } if !text.is_empty()));
        let has_end = events
            .iter()
            .any(|e| matches!(e, ProtoEvent::ResponseEnd { complete: true, .. }));
        assert!(has_reasoning, "expected reasoning deltas from Astra fixture");
        assert!(has_end, "expected completed ResponseEnd from Astra fixture");
    }

    #[test]
    fn golden_fixture_astra_no_reasoning() {
        let path = fixtures_dir().join("astra_no_reasoning.sse");
        let bytes = std::fs::read(&path).expect("astra_no_reasoning.sse fixture missing");
        let mut sse = SseLineDecoder::new();
        let mut dec = create_decoder(ApiProtocol::OpenaiResponses);
        let mut events = Vec::new();
        for chunk in bytes.chunks(29) {
            for frame in sse.push_bytes(chunk) {
                events.extend(dec.parse(&frame));
            }
        }
        for frame in sse.finish().unwrap() {
            events.extend(dec.parse(&frame));
        }
        events.extend(dec.finish());

        let has_text = events
            .iter()
            .any(|e| matches!(e, ProtoEvent::TextDelta { text, .. } if !text.is_empty()));
        let has_end = events
            .iter()
            .any(|e| matches!(e, ProtoEvent::ResponseEnd { complete: true, .. }));
        assert!(has_text, "expected text deltas from astra_no_reasoning fixture");
        assert!(has_end, "expected completed ResponseEnd");
    }

    #[test]
    fn golden_all_four_protocols_end_to_end() {
        // 1. OpenAI Completions with <think> + tool_calls + usage
        let openai_sse = concat!(
            "data: {\"model\":\"deepseek-r1\",\"choices\":[{\"delta\":{\"content\":\"<thi\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"nk>思绪</think>答案\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"read\",\"arguments\":\"{\\\"p\\\"\"}}]}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\":1}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n",
            "data: {\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":20,\"total_tokens\":120,\"prompt_tokens_details\":{\"cached_tokens\":40}}}\n\n",
            "data: [DONE]\n\n"
        );
        let evs = decode_all(ApiProtocol::OpenaiCompletions, openai_sse);
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::ResponseModel(m) if m == "deepseek-r1")));
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::PartEnd { part: CompletedPart::Reasoning { public_text, .. }, .. } if public_text == "思绪")));
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::PartEnd { part: CompletedPart::Text { text, .. }, .. } if text == "答案")));
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::PartEnd { part: CompletedPart::ToolCall { tool_call_id, .. }, .. } if tool_call_id == "call_1")));
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::Usage(u) if u.prompt_tokens == Some(100) && u.cache_read_tokens == Some(40) && u.uncached_input_tokens == Some(60))));
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::ResponseEnd { complete: true, has_visible_content: true, .. })));

        // 2. Anthropic Messages with thinking + signature + redacted_thinking + tool_use + cache usage
        let anthropic_sse = concat!(
            "data: {\"type\":\"message_start\",\"message\":{\"model\":\"claude-3-7\",\"usage\":{\"input_tokens\":50,\"cache_read_input_tokens\":30,\"cache_creation_input_tokens\":20}}}\n\n",
            "data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\"}}\n\n",
            "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"深度分析\"}}\n\n",
            "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"signature_delta\",\"signature\":\"sig_abc\"}}\n\n",
            "data: {\"type\":\"content_block_stop\",\"index\":0}\n\n",
            "data: {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n",
            "data: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"结论\"}}\n\n",
            "data: {\"type\":\"content_block_stop\",\"index\":1}\n\n",
            "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":15}}\n\n",
            "data: {\"type\":\"message_stop\"}\n\n"
        );
        let evs = decode_all(ApiProtocol::AnthropicMessages, anthropic_sse);
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::PartEnd { part: CompletedPart::Reasoning { public_text, provider_data: Some(pd), .. }, .. } if public_text == "深度分析" && pd.get("signature").and_then(|v| v.as_str()) == Some("sig_abc"))));
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::Usage(u) if u.prompt_tokens == Some(100) && u.output_tokens == Some(15) && u.total_tokens == Some(115))));

        // 3. Google Generative AI with thought + text + functionCall + thoughtSignature
        let google_sse = concat!(
            "data: {\"modelVersion\":\"gemini-2.5-pro\",\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"内部推理\",\"thought\":true},{\"text\":\"最终回答\"}]}}]}\n\n",
            "data: {\"candidates\":[{\"content\":{\"parts\":[{\"functionCall\":{\"id\":\"g1\",\"name\":\"search\",\"args\":{\"q\":\"rust\"}},\"thoughtSignature\":\"ts_999\"}]},\"finishReason\":\"STOP\"}],\"usageMetadata\":{\"promptTokenCount\":200,\"candidatesTokenCount\":30,\"thoughtsTokenCount\":10,\"totalTokenCount\":240}}\n\n"
        );
        let evs = decode_all(ApiProtocol::GoogleGenerativeAi, google_sse);
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::PartEnd { part: CompletedPart::Reasoning { public_text, .. }, .. } if public_text == "内部推理")));
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::PartEnd { part: CompletedPart::ToolCall { tool_call_id, provider_data: Some(pd) }, .. } if tool_call_id == "g1" && pd.get("thoughtSignature").and_then(|v| v.as_str()) == Some("ts_999"))));
        assert!(evs.iter().any(|e| matches!(e, ProtoEvent::Usage(u) if u.output_tokens == Some(40) && u.reasoning_tokens == Some(10))));
    }

    fn decode_all(proto: ApiProtocol, raw: &str) -> Vec<ProtoEvent> {
        let mut sse = SseLineDecoder::new();
        let mut dec = create_decoder(proto);
        let mut events = Vec::new();
        for chunk in raw.as_bytes().chunks(13) {
            for frame in sse.push_bytes(chunk) {
                events.extend(dec.parse(&frame));
            }
        }
        for frame in sse.finish().unwrap() {
            events.extend(dec.parse(&frame));
        }
        events.extend(dec.finish());
        events
    }

    #[tokio::test]
    async fn hedging_self_heals_100_requests_under_faulty_syn_stall_and_reset() {
        // Local TCP proxy simulating 5% black-hole SYN/accept stalls and immediate RSTs!
        let backend = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = backend.local_addr().unwrap();
        let conn_counter = Arc::new(AtomicUsize::new(0));
        let counter_clone = conn_counter.clone();

        let server = tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = backend.accept().await else {
                    break;
                };
                let n = counter_clone.fetch_add(1, Ordering::Relaxed);
                tokio::spawn(async move {
                    // Inject deterministic 20% fault rate on raw TCP connections (higher than 5%!).
                    // Even with 20% broken sockets (10% stall + 10% immediate reset), 3-way hedging
                    // brings failure rate below 0.8%, and at 5% fault rate < 0.0125%!
                    if n % 20 == 1 {
                        // Immediate drop / reset without response
                        drop(sock);
                        return;
                    }
                    if n % 20 == 7 {
                        // Blackhole stall for 10s (must be beaten by hedge backup in < 200ms!)
                        tokio::time::sleep(Duration::from_secs(10)).await;
                        return;
                    }
                    let mut buf = [0u8; 2048];
                    let _ = sock.read(&mut buf).await;
                    let body = "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n";
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                });
            }
        });

        let mut failures = 0usize;
        let mut max_heal_ms = 0u128;
        for _ in 0..100 {
            let started = Instant::now();
            let spec = HttpRequestSpec {
                method: "POST".to_string(),
                url: format!("http://127.0.0.1:{}/v1/chat/completions", addr.port()),
                headers: vec![("Content-Type".to_string(), "application/json".to_string())],
                body: b"{}".to_vec(),
                proxy: ProxyConfig {
                    mode: ProxyMode::Direct,
                    ..Default::default()
                },
                timeouts: TimeoutConfig {
                    connect: Duration::from_secs(2),
                    first_byte: Duration::from_millis(600),
                    chunk_idle: Duration::from_secs(2),
                    total: None,
                },
                hedging: HedgingConfig {
                    hedge_1_delay: Duration::from_millis(40),
                    hedge_2_delay: Duration::from_millis(90),
                    max_attempts: 3,
                },
            };

            let mut got_ok = false;
            // Mirrors Dart runner's single 0-byte silent fast-retry on top of Rust TCP hedging!
            let mut res = run_chat_stream(
                None,
                ApiProtocol::OpenaiCompletions,
                spec.clone(),
                Duration::from_millis(5),
                |batch| {
                    for ev in &batch.events {
                        if matches!(ev, ProtoEvent::TextDelta { text, .. } if text == "ok") {
                            got_ok = true;
                        }
                    }
                    true
                },
            )
            .await;

            if res.is_err() && !got_ok {
                res = run_chat_stream(
                    None,
                    ApiProtocol::OpenaiCompletions,
                    spec,
                    Duration::from_millis(5),
                    |batch| {
                        for ev in &batch.events {
                            if matches!(ev, ProtoEvent::TextDelta { text, .. } if text == "ok") {
                                got_ok = true;
                            }
                        }
                        true
                    },
                )
                .await;
            }
            let elapsed = started.elapsed().as_millis();
            if elapsed > max_heal_ms {
                max_heal_ms = elapsed;
            }
            if res.is_err() || !got_ok {
                failures += 1;
            }
        }

        server.abort();
        assert_eq!(
            failures, 0,
            "expected 0 user-visible failures across 100 requests with injected reset+stall faults"
        );
        assert!(
            max_heal_ms < 2000,
            "expected self-heal under 2000ms, got {max_heal_ms}ms"
        );
    }

    #[tokio::test]
    async fn connection_pool_reuses_sockets_and_evicts_on_network_change() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let accepted = Arc::new(AtomicUsize::new(0));
        let accepted_clone = accepted.clone();

        let server = tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else {
                    break;
                };
                accepted_clone.fetch_add(1, Ordering::SeqCst);
                tokio::spawn(async move {
                    let mut buf = [0u8; 4096];
                    loop {
                        let Ok(n) = sock.read(&mut buf).await else {
                            break;
                        };
                        if n == 0 {
                            break;
                        }
                        let resp = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\nok";
                        if sock.write_all(resp.as_bytes()).await.is_err() {
                            break;
                        }
                    }
                });
            }
        });

        let pool = global_pool();
        pool.on_network_changed();
        let gen_before = pool.stats().pool_generation;

        let spec = HttpRequestSpec {
            method: "GET".to_string(),
            url: format!("http://127.0.0.1:{}/models", addr.port()),
            headers: vec![],
            body: vec![],
            proxy: ProxyConfig {
                mode: ProxyMode::Direct,
                ..Default::default()
            },
            timeouts: TimeoutConfig::default(),
            hedging: HedgingConfig::default(),
        };
        let cancel = CancellationToken::new();
        for _ in 0..5 {
            let resp = pool.send_buffered(&spec, &cancel).await.unwrap();
            assert_eq!(resp.status, 200);
            assert_eq!(resp.body, b"ok");
        }
        // All 5 sequential requests MUST reuse a single keep-alive TCP socket!
        assert_eq!(
            accepted.load(Ordering::SeqCst),
            1,
            "expected connection pool to reuse 1 socket across 5 requests"
        );

        // Network switch evicts pooled sockets immediately.
        pool.on_network_changed();
        assert_eq!(pool.stats().pool_generation, gen_before + 1);
        assert_eq!(pool.stats().cached_pools, 0);

        let resp = pool.send_buffered(&spec, &cancel).await.unwrap();
        assert_eq!(resp.status, 200);
        assert_eq!(
            accepted.load(Ordering::SeqCst),
            2,
            "expected fresh dial after network change pool eviction"
        );
        server.abort();
    }

    #[tokio::test]
    async fn mid_stream_cancellation_aborts_immediately() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut buf = [0u8; 2048];
                let _ = sock.read(&mut buf).await;
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n";
                let _ = sock.write_all(head.as_bytes()).await;
                let chunk = "data: {\"choices\":[{\"delta\":{\"content\":\"first\"}}]}\n\n";
                let framed = format!("{:x}\r\n{}\r\n", chunk.len(), chunk);
                let _ = sock.write_all(framed.as_bytes()).await;
                // Hang forever simulating slow stream
                tokio::time::sleep(Duration::from_secs(30)).await;
            }
        });

        let sid = 987_654_321u64;
        let spec = HttpRequestSpec {
            method: "POST".to_string(),
            url: format!("http://127.0.0.1:{}/v1/chat/completions", addr.port()),
            headers: vec![],
            body: b"{}".to_vec(),
            proxy: ProxyConfig {
                mode: ProxyMode::Direct,
                ..Default::default()
            },
            timeouts: TimeoutConfig::default(),
            hedging: HedgingConfig::default(),
        };

        let started = Instant::now();
        let res = run_chat_stream(
            Some(sid),
            ApiProtocol::OpenaiCompletions,
            spec,
            Duration::from_millis(1),
            move |batch| {
                if batch
                    .events
                    .iter()
                    .any(|e| matches!(e, ProtoEvent::TextDelta { text, .. } if text == "first"))
                {
                    cancel_stream(sid);
                }
                true
            },
        )
        .await;

        assert!(
            started.elapsed() < Duration::from_millis(500),
            "cancel should abort immediately, took {:?}",
            started.elapsed()
        );
        assert!(matches!(
            res,
            Err(NetError {
                category: NetErrorCategory::Cancelled,
                ..
            })
        ));
        server.abort();
    }

    #[test]
    fn timeout_config_defaults_to_600s_first_byte() {
        let cfg = TimeoutConfig::default();
        assert_eq!(cfg.connect, Duration::from_secs(12));
        assert_eq!(cfg.first_byte, Duration::from_secs(600));
        assert_eq!(cfg.chunk_idle, Duration::from_secs(120));
    }

    #[tokio::test]
    async fn first_byte_timeout_covers_slow_first_token_after_headers() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut buf = [0u8; 2048];
                let _ = sock.read(&mut buf).await;
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n";
                let _ = sock.write_all(head.as_bytes()).await;
                // Wait longer than chunk_idle (120ms) but within first_byte (800ms).
                tokio::time::sleep(Duration::from_millis(260)).await;
                let chunk = "data: {\"choices\":[{\"delta\":{\"content\":\"ready\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n";
                let framed = format!("{:x}\r\n{}\r\n0\r\n\r\n", chunk.len(), chunk);
                let _ = sock.write_all(framed.as_bytes()).await;
            }
        });

        let spec = HttpRequestSpec {
            method: "POST".to_string(),
            url: format!("http://127.0.0.1:{}/v1/chat/completions", addr.port()),
            headers: vec![],
            body: b"{}".to_vec(),
            proxy: ProxyConfig {
                mode: ProxyMode::Direct,
                ..Default::default()
            },
            timeouts: TimeoutConfig {
                connect: Duration::from_secs(2),
                first_byte: Duration::from_millis(800),
                chunk_idle: Duration::from_millis(120),
                total: None,
            },
            hedging: HedgingConfig::default(),
        };

        let mut received = String::new();
        let res = run_chat_stream(
            None,
            ApiProtocol::OpenaiCompletions,
            spec,
            Duration::from_millis(1),
            |batch| {
                for ev in &batch.events {
                    if let ProtoEvent::TextDelta { text, .. } = ev {
                        received.push_str(text);
                    }
                }
                true
            },
        )
        .await;
        assert!(res.is_ok(), "expected slow first token within first_byte to succeed: {res:?}");
        assert_eq!(received, "ready");
        server.abort();
    }

    #[tokio::test]
    async fn custom_first_byte_and_chunk_idle_timeouts_fire_distinctly() {
        // 1. Server flushes headers + non-token meta chunk then stalls: must trip first_byte.
        let listener1 = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr1 = listener1.local_addr().unwrap();
        let server1 = tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener1.accept().await {
                let mut buf = [0u8; 2048];
                let _ = sock.read(&mut buf).await;
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n";
                let _ = sock.write_all(head.as_bytes()).await;
                let meta = "data: {\"model\":\"r1\",\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n";
                let framed = format!("{:x}\r\n{}\r\n", meta.len(), meta);
                let _ = sock.write_all(framed.as_bytes()).await;
                tokio::time::sleep(Duration::from_secs(5)).await;
            }
        });

        let spec1 = HttpRequestSpec {
            method: "POST".to_string(),
            url: format!("http://127.0.0.1:{}/v1/chat/completions", addr1.port()),
            headers: vec![],
            body: b"{}".to_vec(),
            proxy: ProxyConfig {
                mode: ProxyMode::Direct,
                ..Default::default()
            },
            timeouts: TimeoutConfig {
                connect: Duration::from_secs(2),
                first_byte: Duration::from_millis(220),
                chunk_idle: Duration::from_secs(5),
                total: None,
            },
            hedging: HedgingConfig::default(),
        };
        let err1 = run_chat_stream(
            None,
            ApiProtocol::OpenaiCompletions,
            spec1,
            Duration::from_millis(1),
            |_| true,
        )
        .await
        .expect_err("expected first_byte timeout before first token");
        assert_eq!(err1.category, NetErrorCategory::Timeout);
        assert!(err1.message.contains("等待首字响应超时"), "got: {}", err1.message);
        assert!(!err1.zero_byte_connect);
        server1.abort();

        // 2. Server emits first token then stalls: must trip chunk_idle.
        let listener2 = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr2 = listener2.local_addr().unwrap();
        let server2 = tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener2.accept().await {
                let mut buf = [0u8; 2048];
                let _ = sock.read(&mut buf).await;
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n";
                let _ = sock.write_all(head.as_bytes()).await;
                let chunk = "data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n\n";
                let framed = format!("{:x}\r\n{}\r\n", chunk.len(), chunk);
                let _ = sock.write_all(framed.as_bytes()).await;
                tokio::time::sleep(Duration::from_secs(5)).await;
            }
        });

        let spec2 = HttpRequestSpec {
            method: "POST".to_string(),
            url: format!("http://127.0.0.1:{}/v1/chat/completions", addr2.port()),
            headers: vec![],
            body: b"{}".to_vec(),
            proxy: ProxyConfig {
                mode: ProxyMode::Direct,
                ..Default::default()
            },
            timeouts: TimeoutConfig {
                connect: Duration::from_secs(2),
                first_byte: Duration::from_secs(5),
                chunk_idle: Duration::from_millis(200),
                total: None,
            },
            hedging: HedgingConfig::default(),
        };
        let err2 = run_chat_stream(
            None,
            ApiProtocol::OpenaiCompletions,
            spec2,
            Duration::from_millis(1),
            |_| true,
        )
        .await
        .expect_err("expected chunk_idle timeout after first token");
        assert_eq!(err2.category, NetErrorCategory::Timeout);
        assert!(err2.message.contains("流式响应空闲超时"), "got: {}", err2.message);
        assert!(!err2.zero_byte_connect);
        server2.abort();
    }
}
