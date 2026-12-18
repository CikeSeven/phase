use std::future::Future;
use std::io::Read;
use std::num::NonZeroUsize;
use std::pin::Pin;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::task::{Context, Poll};
use std::time::Duration;

use bytes::Bytes;
use flate2::read::{DeflateDecoder, GzDecoder};
use http::{HeaderMap, HeaderName, HeaderValue, Method, Request, Uri};
use http_body_util::{BodyExt, Full};
use hyper::body::Incoming;
use hyper::rt::{Read as HyperRead, ReadBufCursor, Write as HyperWrite};
use hyper_util::client::legacy::connect::{Connected, Connection};
use hyper_util::client::legacy::Client;
use hyper_util::rt::{TokioExecutor, TokioIo, TokioTimer};
use lru::LruCache;
use rustls::pki_types::ServerName;
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;
use tokio_rustls::TlsConnector;
use tokio_util::sync::CancellationToken;
use tower_service::Service;

use crate::error::{map_http_response_error, NetError, NetErrorCategory};
use crate::hedging::{dial_tcp_hedged, HedgingConfig};
use crate::proxy::{
    establish_http_tunnel, establish_socks5, resolve_effective_proxy, EffectiveProxy, ProxyConfig,
};
use crate::tls::shared_tls_config;

/// Unified 4-stage network timeout budget.
#[derive(Debug, Clone, Copy)]
pub struct TimeoutConfig {
    pub connect: Duration,
    pub first_byte: Duration,
    pub chunk_idle: Duration,
    pub total: Option<Duration>,
}

impl Default for TimeoutConfig {
    fn default() -> Self {
        Self {
            connect: Duration::from_secs(12),
            first_byte: Duration::from_secs(600),
            chunk_idle: Duration::from_secs(120),
            total: None,
        }
    }
}

pub(crate) fn format_timeout_duration(duration: Duration) -> String {
    let secs = duration.as_secs();
    if secs > 0 {
        format!("{secs}s")
    } else {
        format!("{}ms", duration.as_millis())
    }
}

/// Complete HTTP request descriptor passed to `phase-net`.
#[derive(Debug, Clone)]
pub struct HttpRequestSpec {
    pub method: String,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
    pub proxy: ProxyConfig,
    pub timeouts: TimeoutConfig,
    pub hedging: HedgingConfig,
}

/// Complete buffered HTTP response for non-streaming calls (`listModels`, `models.dev`, media APIs).
#[derive(Debug, Clone)]
pub struct HttpResponseData {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

/// Process-wide pool telemetry for verification & diagnostics (contains zero secrets).
#[derive(Debug, Clone, Copy, Default)]
pub struct PoolStats {
    pub pool_generation: u64,
    pub cached_pools: u64,
    pub total_requests: u64,
    pub total_dials: u64,
    pub hedged_wins: u64,
    pub evictions: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct PoolKey {
    proxy_hash: u64,
    scheme: String,
    host: String,
    port: u16,
    hedge_1_ms: u64,
    hedge_2_ms: u64,
    connect_ms: u64,
}

/// Polymorphic transport stream supporting both plaintext TCP and rustls TLS.
pub enum PhaseStream {
    Plain(TokioIo<TcpStream>),
    Tls(TokioIo<TlsStream<TcpStream>>),
}

impl PhaseStream {
    fn is_h2(&self) -> bool {
        match self {
            Self::Plain(_) => false,
            Self::Tls(io) => io.inner().get_ref().1.alpn_protocol() == Some(b"h2"),
        }
    }
}

impl HyperRead for PhaseStream {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: ReadBufCursor<'_>,
    ) -> Poll<std::io::Result<()>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_read(cx, buf),
            Self::Tls(s) => Pin::new(s).poll_read(cx, buf),
        }
    }
}

impl HyperWrite for PhaseStream {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_write(cx, buf),
            Self::Tls(s) => Pin::new(s).poll_write(cx, buf),
        }
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_flush(cx),
            Self::Tls(s) => Pin::new(s).poll_flush(cx),
        }
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_shutdown(cx),
            Self::Tls(s) => Pin::new(s).poll_shutdown(cx),
        }
    }

    fn is_write_vectored(&self) -> bool {
        match self {
            Self::Plain(s) => s.is_write_vectored(),
            Self::Tls(s) => s.is_write_vectored(),
        }
    }

    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[std::io::IoSlice<'_>],
    ) -> Poll<std::io::Result<usize>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_write_vectored(cx, bufs),
            Self::Tls(s) => Pin::new(s).poll_write_vectored(cx, bufs),
        }
    }
}

impl Connection for PhaseStream {
    fn connected(&self) -> Connected {
        let conn = Connected::new();
        if self.is_h2() {
            conn.negotiated_h2()
        } else {
            conn
        }
    }
}

/// Wrap `PhaseStream` with explicit `is_proxy` metadata when connecting plaintext HTTP via HTTP proxy.
pub struct PhaseConnection {
    inner: PhaseStream,
    is_http_proxy: bool,
}

impl HyperRead for PhaseConnection {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: ReadBufCursor<'_>,
    ) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_read(cx, buf)
    }
}

impl HyperWrite for PhaseConnection {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        Pin::new(&mut self.get_mut().inner).poll_write(cx, buf)
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_flush(cx)
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_shutdown(cx)
    }

    fn is_write_vectored(&self) -> bool {
        self.inner.is_write_vectored()
    }

    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[std::io::IoSlice<'_>],
    ) -> Poll<std::io::Result<usize>> {
        Pin::new(&mut self.get_mut().inner).poll_write_vectored(cx, bufs)
    }
}

impl Connection for PhaseConnection {
    fn connected(&self) -> Connected {
        let mut conn = self.inner.connected();
        if self.is_http_proxy {
            conn = conn.proxy(true);
        }
        conn
    }
}

// Keep unused AsyncRead/AsyncWrite import satisfied on all targets.
#[allow(dead_code)]
fn _assert_async_io_traits<T: AsyncRead + AsyncWrite>(_x: &T) {
    let _ = ReadBuf::new(&mut []);
}

#[derive(Clone)]
struct PhaseConnector {
    proxy: EffectiveProxy,
    hedging: HedgingConfig,
    connect_timeout: Duration,
    metrics: Arc<PoolMetrics>,
}

impl Service<Uri> for PhaseConnector {
    type Response = PhaseConnection;
    type Error = NetError;
    type Future = Pin<Box<dyn Future<Output = Result<Self::Response, Self::Error>> + Send>>;

    fn poll_ready(&mut self, _cx: &mut Context<'_>) -> Poll<Result<(), Self::Error>> {
        Poll::Ready(Ok(()))
    }

    fn call(&mut self, uri: Uri) -> Self::Future {
        let proxy = self.proxy.clone();
        let hedging = self.hedging;
        let timeout = self.connect_timeout;
        let metrics = self.metrics.clone();

        Box::pin(async move {
            metrics.total_dials.fetch_add(1, Ordering::Relaxed);
            let is_https = uri
                .scheme_str()
                .map(|s| s.eq_ignore_ascii_case("https"))
                .unwrap_or(false);
            let host = uri
                .host()
                .ok_or_else(|| NetError::new(NetErrorCategory::Config, "请求地址缺少主机名"))?
                .to_string();
            let port = uri.port_u16().unwrap_or(if is_https { 443 } else { 80 });

            let (tcp, hedged_win, is_http_proxy) = match &proxy {
                EffectiveProxy::Direct => {
                    let (stream, win) = dial_tcp_hedged(&host, port, hedging, timeout).await?;
                    (stream, win, false)
                }
                EffectiveProxy::Http {
                    host: phost,
                    port: pport,
                    ..
                } => {
                    if is_https {
                        let auth = proxy.basic_proxy_auth_header();
                        let (stream, win) = establish_http_tunnel(
                            phost,
                            *pport,
                            auth.as_deref().map(|z| z.as_str()),
                            &host,
                            port,
                            hedging,
                            timeout,
                        )
                        .await?;
                        (stream, win, false)
                    } else {
                        let (stream, win) =
                            dial_tcp_hedged(phost, *pport, hedging, timeout).await?;
                        (stream, win, true)
                    }
                }
                EffectiveProxy::Socks5 {
                    host: phost,
                    port: pport,
                    username,
                    password,
                } => {
                    let (stream, win) = establish_socks5(
                        phost,
                        *pport,
                        username.as_deref().map(|z| z.as_str()),
                        password.as_deref().map(|z| z.as_str()),
                        &host,
                        port,
                        hedging,
                        timeout,
                    )
                    .await?;
                    (stream, win, false)
                }
            };

            if hedged_win {
                metrics.hedged_wins.fetch_add(1, Ordering::Relaxed);
            }

            if !is_https {
                return Ok(PhaseConnection {
                    inner: PhaseStream::Plain(TokioIo::new(tcp)),
                    is_http_proxy,
                });
            }

            let bare_host = host
                .strip_prefix('[')
                .and_then(|s| s.strip_suffix(']'))
                .unwrap_or(&host)
                .to_string();
            let server_name = ServerName::try_from(bare_host).map_err(|_| {
                NetError::new(NetErrorCategory::Config, "无效的 TLS 服务器名称")
                    .with_retryable(false)
            })?;
            let connector = TlsConnector::from(shared_tls_config());
            let tls_stream = tokio::time::timeout(timeout, connector.connect(server_name, tcp))
                .await
                .map_err(|_| {
                    NetError::new(NetErrorCategory::Timeout, "TLS 握手超时")
                        .with_zero_byte_connect(true)
                })?
                .map_err(|e| classify_tls_handshake_error(&e.to_string()))?;

            Ok(PhaseConnection {
                inner: PhaseStream::Tls(TokioIo::new(tls_stream)),
                is_http_proxy: false,
            })
        })
    }
}

struct PoolMetrics {
    pool_generation: AtomicU64,
    total_requests: AtomicU64,
    total_dials: AtomicU64,
    hedged_wins: AtomicU64,
    evictions: AtomicU64,
}

impl PoolMetrics {
    fn new() -> Self {
        Self {
            pool_generation: AtomicU64::new(1),
            total_requests: AtomicU64::new(0),
            total_dials: AtomicU64::new(0),
            hedged_wins: AtomicU64::new(0),
            evictions: AtomicU64::new(0),
        }
    }
}

type HyperClient = Client<PhaseConnector, Full<Bytes>>;

struct PoolState {
    generation: u64,
    clients: LruCache<PoolKey, HyperClient>,
}

/// Process-wide HTTP/2 & HTTP/1.1 connection pool manager (LRU capacity 16).
pub struct GlobalNetPool {
    state: Mutex<PoolState>,
    metrics: Arc<PoolMetrics>,
}

static GLOBAL_POOL: OnceLock<GlobalNetPool> = OnceLock::new();

pub fn global_pool() -> &'static GlobalNetPool {
    GLOBAL_POOL.get_or_init(|| GlobalNetPool {
        state: Mutex::new(PoolState {
            generation: 1,
            clients: LruCache::new(NonZeroUsize::new(16).unwrap()),
        }),
        metrics: Arc::new(PoolMetrics::new()),
    })
}

impl GlobalNetPool {
    /// Evicts all pooled connections immediately (triggered by Android `ConnectivityManager`
    /// network change or explicit pool reset).
    pub fn on_network_changed(&self) {
        let next_gen = self.metrics.pool_generation.fetch_add(1, Ordering::SeqCst) + 1;
        if let Ok(mut guard) = self.state.lock() {
            let evicted = guard.clients.len() as u64;
            guard.clients.clear();
            guard.generation = next_gen;
            self.metrics.evictions.fetch_add(evicted, Ordering::Relaxed);
        }
    }

    pub fn stats(&self) -> PoolStats {
        let cached_pools = self
            .state
            .lock()
            .map(|g| g.clients.len() as u64)
            .unwrap_or(0);
        PoolStats {
            pool_generation: self.metrics.pool_generation.load(Ordering::Relaxed),
            cached_pools,
            total_requests: self.metrics.total_requests.load(Ordering::Relaxed),
            total_dials: self.metrics.total_dials.load(Ordering::Relaxed),
            hedged_wins: self.metrics.hedged_wins.load(Ordering::Relaxed),
            evictions: self.metrics.evictions.load(Ordering::Relaxed),
        }
    }

    fn get_or_create_client(
        &self,
        uri: &Uri,
        effective_proxy: &EffectiveProxy,
        hedging: HedgingConfig,
        connect_timeout: Duration,
    ) -> HyperClient {
        let scheme = uri.scheme_str().unwrap_or("https").to_ascii_lowercase();
        let host = uri.host().unwrap_or("").to_ascii_lowercase();
        let port = uri
            .port_u16()
            .unwrap_or(if scheme == "https" { 443 } else { 80 });
        let key = PoolKey {
            proxy_hash: effective_proxy.pool_key_hash(),
            scheme,
            host,
            port,
            hedge_1_ms: hedging.hedge_1_delay.as_millis() as u64,
            hedge_2_ms: hedging.hedge_2_delay.as_millis() as u64,
            connect_ms: connect_timeout.as_millis() as u64,
        };

        let mut guard = self.state.lock().unwrap();
        if let Some(existing) = guard.clients.get(&key) {
            return existing.clone();
        }

        let connector = PhaseConnector {
            proxy: effective_proxy.clone(),
            hedging,
            connect_timeout,
            metrics: self.metrics.clone(),
        };
        let client = Client::builder(TokioExecutor::new())
            .timer(TokioTimer::new())
            .pool_timer(TokioTimer::new())
            .pool_idle_timeout(Duration::from_secs(45))
            .pool_max_idle_per_host(6)
            .http2_adaptive_window(true)
            .http2_keep_alive_interval(Duration::from_secs(20))
            .http2_keep_alive_timeout(Duration::from_secs(10))
            .http2_keep_alive_while_idle(true)
            .build(connector);

        if guard.clients.len() >= 16 {
            self.metrics.evictions.fetch_add(1, Ordering::Relaxed);
        }
        guard.clients.put(key, client.clone());
        client
    }

    /// Sends an HTTP request and returns `(status, headers, streaming_body)` once response headers arrive.
    pub async fn send_streaming(
        &self,
        spec: &HttpRequestSpec,
        cancel: &CancellationToken,
    ) -> Result<(u16, HeaderMap, Incoming), NetError> {
        if cancel.is_cancelled() {
            return Err(NetError::new(NetErrorCategory::Cancelled, "请求已取消").with_retryable(false));
        }

        let uri: Uri = spec.url.parse().map_err(|_| {
            NetError::new(NetErrorCategory::Config, "服务商地址格式无效").with_retryable(false)
        })?;
        let scheme = uri.scheme_str().unwrap_or("");
        if !scheme.eq_ignore_ascii_case("http") && !scheme.eq_ignore_ascii_case("https") {
            return Err(NetError::new(NetErrorCategory::Config, "仅支持 HTTP/HTTPS 协议")
                .with_retryable(false));
        }
        let method = Method::from_bytes(spec.method.as_bytes()).map_err(|_| {
            NetError::new(NetErrorCategory::Config, "无效的 HTTP 方法").with_retryable(false)
        })?;

        let effective_proxy = resolve_effective_proxy(&spec.proxy, &uri);
        let client =
            self.get_or_create_client(&uri, &effective_proxy, spec.hedging, spec.timeouts.connect);
        self.metrics.total_requests.fetch_add(1, Ordering::Relaxed);

        let is_plain_http = scheme.eq_ignore_ascii_case("http");
        let proxy_auth = if is_plain_http {
            effective_proxy.basic_proxy_auth_header()
        } else {
            None
        };

        let mut req_builder = Request::builder().method(method).uri(uri.clone());
        let mut has_accept_encoding = false;
        let mut has_user_agent = false;
        for (k, v) in &spec.headers {
            let name = HeaderName::from_bytes(k.as_bytes()).map_err(|_| {
                NetError::new(NetErrorCategory::Config, format!("无效的请求头名称: {k}"))
                    .with_retryable(false)
            })?;
            let val = HeaderValue::from_str(v).map_err(|_| {
                NetError::new(NetErrorCategory::Config, format!("请求头 {k} 包含非法字符"))
                    .with_retryable(false)
            })?;
            if name == http::header::ACCEPT_ENCODING {
                has_accept_encoding = true;
            }
            if name == http::header::USER_AGENT {
                has_user_agent = true;
            }
            req_builder = req_builder.header(name, val);
        }
        if let Some(auth) = proxy_auth {
            if let Ok(val) = HeaderValue::from_str(auth.as_str()) {
                req_builder = req_builder.header(http::header::PROXY_AUTHORIZATION, val);
            }
        }
        if !has_accept_encoding {
            req_builder = req_builder.header(http::header::ACCEPT_ENCODING, "gzip, deflate");
        }
        if !has_user_agent {
            req_builder = req_builder.header(http::header::USER_AGENT, "Phase/2.0");
        }

        let body = Full::new(Bytes::copy_from_slice(&spec.body));
        let request = req_builder.body(body).map_err(|e| {
            NetError::new(NetErrorCategory::Config, format!("构造请求失败: {e}"))
                .with_retryable(false)
        })?;

        let response = tokio::select! {
            biased;
            _ = cancel.cancelled() => {
                return Err(NetError::new(NetErrorCategory::Cancelled, "请求已取消").with_retryable(false));
            }
            res = tokio::time::timeout(spec.timeouts.first_byte, client.request(request)) => {
                match res {
                    Ok(Ok(resp)) => resp,
                    Ok(Err(err)) => return Err(classify_hyper_client_error(err)),
                    Err(_) => {
                        return Err(NetError::new(
                            NetErrorCategory::Timeout,
                            format!(
                                "等待首字节响应超时（{}）",
                                format_timeout_duration(spec.timeouts.first_byte),
                            ),
                        )
                        .with_zero_byte_connect(true));
                    }
                }
            }
        };

        let status = response.status().as_u16();
        let headers = response.headers().clone();
        Ok((status, headers, response.into_body()))
    }

    /// Executes a complete buffered HTTP request (used by `listModels`, `models.dev`, image/video APIs).
    pub async fn send_buffered(
        &self,
        spec: &HttpRequestSpec,
        cancel: &CancellationToken,
    ) -> Result<HttpResponseData, NetError> {
        let (status, headers, body_stream) = self.send_streaming(spec, cancel).await?;
        let raw_bytes = collect_body_with_timeout(body_stream, spec.timeouts.chunk_idle, cancel).await?;
        let decoded_bytes = maybe_decompress(&headers, raw_bytes)?;

        let out_headers: Vec<(String, String)> = headers
            .iter()
            .filter_map(|(k, v)| {
                v.to_str()
                    .ok()
                    .map(|val| (k.as_str().to_string(), val.to_string()))
            })
            .collect();

        Ok(HttpResponseData {
            status,
            headers: out_headers,
            body: decoded_bytes,
        })
    }
}

pub async fn collect_body_with_timeout(
    mut body: Incoming,
    idle_timeout: Duration,
    cancel: &CancellationToken,
) -> Result<Vec<u8>, NetError> {
    let mut out = Vec::new();
    loop {
        let frame = tokio::select! {
            biased;
            _ = cancel.cancelled() => {
                return Err(NetError::new(NetErrorCategory::Cancelled, "请求已取消").with_retryable(false));
            }
            res = tokio::time::timeout(idle_timeout, body.frame()) => {
                match res {
                    Ok(Some(Ok(frame))) => frame,
                    Ok(Some(Err(e))) => {
                        return Err(NetError::new(
                            NetErrorCategory::Network,
                            format!("响应流读取中断: {e}"),
                        ));
                    }
                    Ok(None) => break,
                    Err(_) => {
                        return Err(NetError::new(
                            NetErrorCategory::Timeout,
                            format!("响应流空闲超时（{}）", format_timeout_duration(idle_timeout)),
                        ));
                    }
                }
            }
        };
        if let Ok(data) = frame.into_data() {
            out.extend_from_slice(&data);
        }
    }
    Ok(out)
}

pub fn maybe_decompress(headers: &HeaderMap, raw: Vec<u8>) -> Result<Vec<u8>, NetError> {
    let encoding = headers
        .get(http::header::CONTENT_ENCODING)
        .and_then(|v| v.to_str().ok())
        .map(|s| s.trim().to_ascii_lowercase());
    match encoding.as_deref() {
        Some("gzip") | Some("x-gzip") => {
            let mut dec = GzDecoder::new(raw.as_slice());
            let mut out = Vec::with_capacity(raw.len() * 2);
            dec.read_to_end(&mut out).map_err(|e| {
                NetError::new(NetErrorCategory::Network, format!("Gzip 解压失败: {e}"))
            })?;
            Ok(out)
        }
        Some("deflate") => {
            let mut dec = DeflateDecoder::new(raw.as_slice());
            let mut out = Vec::with_capacity(raw.len() * 2);
            dec.read_to_end(&mut out).map_err(|e| {
                NetError::new(NetErrorCategory::Network, format!("Deflate 解压失败: {e}"))
            })?;
            Ok(out)
        }
        _ => Ok(raw),
    }
}

/// Helper to read a non-2xx error response body and map it via `map_http_response_error`.
pub async fn read_http_error(
    status: u16,
    headers: &HeaderMap,
    body: Incoming,
    cancel: &CancellationToken,
) -> NetError {
    let raw = collect_body_with_timeout(body, Duration::from_secs(15), cancel)
        .await
        .ok()
        .and_then(|bytes| maybe_decompress(headers, bytes).ok());
    let text = raw.map(|b| String::from_utf8_lossy(&b).into_owned());
    map_http_response_error(status, text.as_deref(), Some(headers))
}

fn classify_tls_handshake_error(msg: &str) -> NetError {
    let lower = msg.to_ascii_lowercase();
    let is_cert = lower.contains("certificate") || lower.contains("invalidpeer");
    NetError::new(
        NetErrorCategory::Network,
        if is_cert {
            format!("证书验证失败: {msg}")
        } else {
            format!("TLS 握手失败: {msg}")
        },
    )
    .with_retryable(!is_cert)
    .with_zero_byte_connect(!is_cert)
}

fn classify_hyper_client_error(err: hyper_util::client::legacy::Error) -> NetError {
    // Walk error source chain to recover rich `NetError` emitted by `PhaseConnector`.
    let mut current: Option<&(dyn std::error::Error + 'static)> = Some(&err);
    while let Some(e) = current {
        if let Some(net_err) = e.downcast_ref::<NetError>() {
            return net_err.clone();
        }
        current = e.source();
    }
    let is_connect = err.is_connect();
    // `classify_hyper_client_error` only runs when `client.request(request)` failed before
    // receiving any HTTP response status/headers (0 bytes received — including TCP connect
    // failures and stale keep-alive socket resets), so zero_byte_connect is always true.
    NetError::new(
        NetErrorCategory::Network,
        if is_connect {
            format!("网络连接失败: {err}")
        } else {
            format!("传输中断: {err}")
        },
    )
    .with_zero_byte_connect(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classifies_tls_certificate_error_as_non_retryable() {
        let err = classify_tls_handshake_error("invalid peer certificate: Revoked");
        assert_eq!(err.category, NetErrorCategory::Network);
        assert_eq!(err.message, "证书验证失败: invalid peer certificate: Revoked");
        assert!(!err.retryable);
        assert!(!err.zero_byte_connect);
    }

    #[test]
    fn classifies_generic_tls_handshake_error_as_retryable_zero_byte() {
        let err = classify_tls_handshake_error("unexpected eof during handshake");
        assert_eq!(err.category, NetErrorCategory::Network);
        assert_eq!(err.message, "TLS 握手失败: unexpected eof during handshake");
        assert!(err.retryable);
        assert!(err.zero_byte_connect);
    }
}
