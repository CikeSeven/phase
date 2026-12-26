use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::sync::{OnceLock, RwLock};
use std::time::Duration;

use base64::Engine as _;
use http::Uri;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio_socks::tcp::Socks5Stream;
use zeroize::Zeroizing;

use crate::error::{NetError, NetErrorCategory};
use crate::hedging::{
    configure_tcp_socket, race_hedged_connect, AttemptError, HedgingConfig,
};

/// Proxy routing mode matching Dart `ProxyMode`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum ProxyMode {
    System = 0,
    Direct = 1,
    Http = 2,
    Socks5 = 3,
}

/// Per-request proxy configuration. Credentials are stored inside `Zeroizing<String>`
/// and never persisted or written to logs.
#[derive(Debug, Clone)]
pub struct ProxyConfig {
    pub mode: ProxyMode,
    pub host: Option<String>,
    pub port: Option<u16>,
    pub username: Option<Zeroizing<String>>,
    pub password: Option<Zeroizing<String>>,
}

impl Default for ProxyConfig {
    fn default() -> Self {
        Self {
            mode: ProxyMode::System,
            host: None,
            port: None,
            username: None,
            password: None,
        }
    }
}

#[derive(Debug, Clone)]
pub struct SystemProxyInfo {
    pub host: String,
    pub port: u16,
    pub exclusion_list: Vec<String>,
}

static SYSTEM_PROXY: OnceLock<RwLock<Option<SystemProxyInfo>>> = OnceLock::new();

fn system_proxy_cell() -> &'static RwLock<Option<SystemProxyInfo>> {
    SYSTEM_PROXY.get_or_init(|| RwLock::new(None))
}

/// Updates the process-wide Android/OS system HTTP proxy snapshot pushed from
/// `ConnectivityManager.onLinkPropertiesChanged`.
pub fn set_system_proxy(host: Option<String>, port: Option<u16>, exclusion_list: Vec<String>) {
    let next = match (host, port) {
        (Some(h), Some(p)) if !h.trim().is_empty() && p > 0 => Some(SystemProxyInfo {
            host: h.trim().to_string(),
            port: p,
            exclusion_list,
        }),
        _ => None,
    };
    if let Ok(mut guard) = system_proxy_cell().write() {
        *guard = next;
    }
}

pub fn get_system_proxy() -> Option<SystemProxyInfo> {
    system_proxy_cell().read().ok().and_then(|g| g.clone())
}

#[derive(Debug, Clone)]
pub enum EffectiveProxy {
    Direct,
    Http {
        host: String,
        port: u16,
        username: Option<Zeroizing<String>>,
        password: Option<Zeroizing<String>>,
    },
    Socks5 {
        host: String,
        port: u16,
        username: Option<Zeroizing<String>>,
        password: Option<Zeroizing<String>>,
    },
}

impl EffectiveProxy {
    /// Returns a collision-resistant hash suitable for pooling without exposing secrets.
    pub fn pool_key_hash(&self) -> u64 {
        let mut h = DefaultHasher::new();
        match self {
            Self::Direct => {
                0u8.hash(&mut h);
            }
            Self::Http {
                host,
                port,
                username,
                password,
            } => {
                1u8.hash(&mut h);
                host.to_ascii_lowercase().hash(&mut h);
                port.hash(&mut h);
                username.as_deref().hash(&mut h);
                password.as_deref().hash(&mut h);
            }
            Self::Socks5 {
                host,
                port,
                username,
                password,
            } => {
                2u8.hash(&mut h);
                host.to_ascii_lowercase().hash(&mut h);
                port.hash(&mut h);
                username.as_deref().hash(&mut h);
                password.as_deref().hash(&mut h);
            }
        }
        h.finish()
    }

    pub fn basic_proxy_auth_header(&self) -> Option<Zeroizing<String>> {
        match self {
            Self::Http {
                username, password, ..
            } => {
                let u = username.as_deref().map_or("", String::as_str);
                let p = password.as_deref().map_or("", String::as_str);
                if u.is_empty() && p.is_empty() {
                    return None;
                }
                let combined = Zeroizing::new(format!("{u}:{p}"));
                let b64 = base64::engine::general_purpose::STANDARD.encode(combined.as_bytes());
                Some(Zeroizing::new(format!("Basic {b64}")))
            }
            _ => None,
        }
    }
}

/// Resolves the effective proxy for a target URI considering explicit config,
/// Android system proxy callback, and standard POSIX `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY` env vars.
pub fn resolve_effective_proxy(config: &ProxyConfig, target: &Uri) -> EffectiveProxy {
    let target_host = target.host().unwrap_or("");
    match config.mode {
        ProxyMode::Direct => EffectiveProxy::Direct,
        ProxyMode::Http => match (&config.host, config.port) {
            (Some(host), Some(port)) if !host.trim().is_empty() && port > 0 => {
                EffectiveProxy::Http {
                    host: strip_brackets(host.trim()).to_string(),
                    port,
                    username: config.username.clone(),
                    password: config.password.clone(),
                }
            }
            _ => EffectiveProxy::Direct,
        },
        ProxyMode::Socks5 => match (&config.host, config.port) {
            (Some(host), Some(port)) if !host.trim().is_empty() && port > 0 => {
                EffectiveProxy::Socks5 {
                    host: strip_brackets(host.trim()).to_string(),
                    port,
                    username: config.username.clone(),
                    password: config.password.clone(),
                }
            }
            _ => EffectiveProxy::Direct,
        },
        ProxyMode::System => {
            if is_loopback_host(target_host) {
                return EffectiveProxy::Direct;
            }
            if let Some(sys) = get_system_proxy() {
                if !host_matches_exclusions(target_host, &sys.exclusion_list) {
                    return EffectiveProxy::Http {
                        host: strip_brackets(&sys.host).to_string(),
                        port: sys.port,
                        username: None,
                        password: None,
                    };
                }
                return EffectiveProxy::Direct;
            }
            resolve_env_proxy(target)
        }
    }
}

fn resolve_env_proxy(target: &Uri) -> EffectiveProxy {
    let target_host = target.host().unwrap_or("");
    let no_proxy = std::env::var("NO_PROXY")
        .or_else(|_| std::env::var("no_proxy"))
        .unwrap_or_default();
    if !no_proxy.is_empty() {
        let patterns: Vec<String> = no_proxy
            .split(',')
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .collect();
        if host_matches_exclusions(target_host, &patterns) {
            return EffectiveProxy::Direct;
        }
    }
    let is_https = target.scheme_str().unwrap_or("https").eq_ignore_ascii_case("https");
    let raw = if is_https {
        std::env::var("HTTPS_PROXY")
            .or_else(|_| std::env::var("https_proxy"))
            .or_else(|_| std::env::var("ALL_PROXY"))
            .or_else(|_| std::env::var("all_proxy"))
    } else {
        std::env::var("HTTP_PROXY")
            .or_else(|_| std::env::var("http_proxy"))
            .or_else(|_| std::env::var("ALL_PROXY"))
            .or_else(|_| std::env::var("all_proxy"))
    };
    let Ok(raw) = raw else {
        return EffectiveProxy::Direct;
    };
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return EffectiveProxy::Direct;
    }
    let parsed_str = if trimmed.contains("://") {
        trimmed.to_string()
    } else {
        format!("http://{trimmed}")
    };
    let Ok(url) = url::Url::parse(&parsed_str) else {
        return EffectiveProxy::Direct;
    };
    let Some(host) = url.host_str() else {
        return EffectiveProxy::Direct;
    };
    let scheme = url.scheme().to_ascii_lowercase();
    let default_port = match scheme.as_str() {
        "socks5" | "socks5h" => 1080,
        "https" => 443,
        _ => 8080,
    };
    let port = url.port().unwrap_or(default_port);
    let username = if url.username().is_empty() {
        None
    } else {
        Some(Zeroizing::new(url.username().to_string()))
    };
    let password = url.password().map(|p| Zeroizing::new(p.to_string()));
    if scheme == "socks5" || scheme == "socks5h" {
        EffectiveProxy::Socks5 {
            host: strip_brackets(host).to_string(),
            port,
            username,
            password,
        }
    } else {
        EffectiveProxy::Http {
            host: strip_brackets(host).to_string(),
            port,
            username,
            password,
        }
    }
}

fn is_loopback_host(host: &str) -> bool {
    let bare = strip_brackets(host).to_ascii_lowercase();
    bare == "localhost" || bare == "127.0.0.1" || bare == "::1"
}

fn strip_brackets(host: &str) -> &str {
    host.strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(host)
}

pub fn format_authority_host(host: &str) -> String {
    let bare = strip_brackets(host);
    if bare.contains(':') {
        format!("[{bare}]")
    } else {
        bare.to_string()
    }
}

fn host_matches_exclusions(host: &str, exclusions: &[String]) -> bool {
    let bare = strip_brackets(host).to_ascii_lowercase();
    for pat in exclusions {
        let p = pat.trim().to_ascii_lowercase();
        if p.is_empty() {
            continue;
        }
        if p == "*" {
            return true;
        }
        let clean = p.trim_start_matches('*').trim_start_matches('.');
        if clean.is_empty() {
            continue;
        }
        if bare == clean || bare.ends_with(&format!(".{clean}")) {
            return true;
        }
    }
    false
}

/// Runs HTTP `CONNECT` tunnel negotiation over an already-connected proxy `TcpStream`.
pub async fn handshake_http_tunnel(
    mut stream: TcpStream,
    auth_header: Option<&str>,
    target_host: &str,
    target_port: u16,
) -> Result<TcpStream, NetError> {
    let authority = format!("{}:{}", format_authority_host(target_host), target_port);
    let mut req = Zeroizing::new(format!(
        "CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\nProxy-Connection: Keep-Alive\r\n"
    ));
    if let Some(auth) = auth_header {
        req.push_str("Proxy-Authorization: ");
        req.push_str(auth);
        req.push_str("\r\n");
    }
    req.push_str("\r\n");

    stream.write_all(req.as_bytes()).await.map_err(|e| {
        NetError::new(
            NetErrorCategory::Network,
            format!("HTTP 代理隧道握手写入失败: {e}"),
        )
        .with_zero_byte_connect(true)
    })?;

    let mut buf = Vec::with_capacity(512);
    let mut byte = [0u8; 1];
    while buf.len() < 16_384 {
        let n = stream.read(&mut byte).await.map_err(|e| {
            NetError::new(
                NetErrorCategory::Network,
                format!("HTTP 代理隧道握手读取失败: {e}"),
            )
            .with_zero_byte_connect(true)
        })?;
        if n == 0 {
            return Err(NetError::new(
                NetErrorCategory::Network,
                "HTTP 代理在 CONNECT 握手期间断开连接",
            )
            .with_zero_byte_connect(true));
        }
        buf.push(byte[0]);
        if buf.ends_with(b"\r\n\r\n") {
            break;
        }
    }
    let header_str = String::from_utf8_lossy(&buf);
    let status_line = header_str.lines().next().unwrap_or("");
    let code: u16 = status_line
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    if code == 407 {
        return Err(NetError::new(
            NetErrorCategory::Auth,
            "HTTP 代理认证失败（407 Proxy Authentication Required）",
        )
        .with_retryable(false));
    }
    if !(200..300).contains(&code) {
        return Err(NetError::new(
            NetErrorCategory::Network,
            format!("HTTP 代理拒绝建立隧道（状态码 {code}）"),
        )
        .with_zero_byte_connect(true));
    }
    Ok(stream)
}

/// Establishes an HTTP `CONNECT` tunnel through an HTTP proxy to `target_host:target_port`,
/// hedging both TCP connect and CONNECT handshake under one shared `timeout` budget.
pub async fn establish_http_tunnel(
    proxy_host: &str,
    proxy_port: u16,
    auth_header: Option<&str>,
    target_host: &str,
    target_port: u16,
    hedging: HedgingConfig,
    timeout: Duration,
) -> Result<(TcpStream, bool), NetError> {
    let auth = auth_header.map(|s| Zeroizing::new(s.to_string()));
    let target_host = target_host.to_string();
    race_hedged_connect(proxy_host, proxy_port, hedging, timeout, move |addr| {
        let auth = auth.clone();
        let target_host = target_host.clone();
        async move {
            let stream = TcpStream::connect(addr)
                .await
                .map_err(|e| AttemptError::tcp(&e))?;
            configure_tcp_socket(&stream);
            handshake_http_tunnel(
                stream,
                auth.as_deref().map(String::as_str),
                &target_host,
                target_port,
            )
            .await
            .map_err(AttemptError::proxy)
        }
    })
    .await
}

/// Runs SOCKS5 negotiation (remote DNS resolution, RFC 1928 / 1929) over an already-connected
/// proxy `TcpStream`.
pub async fn handshake_socks5(
    tcp: TcpStream,
    username: Option<&str>,
    password: Option<&str>,
    target_host: &str,
    target_port: u16,
) -> Result<TcpStream, NetError> {
    let target = (strip_brackets(target_host).to_string(), target_port);
    let socks = match (username, password) {
        (Some(u), Some(p)) if !u.is_empty() || !p.is_empty() => {
            Socks5Stream::connect_with_password_and_socket(tcp, target, u, p).await
        }
        (Some(u), None) if !u.is_empty() => {
            Socks5Stream::connect_with_password_and_socket(tcp, target, u, "").await
        }
        _ => Socks5Stream::connect_with_socket(tcp, target).await,
    };
    socks.map(|s| s.into_inner()).map_err(|e| {
        let is_auth = matches!(
            e,
            tokio_socks::Error::NoAcceptableAuthMethods
                | tokio_socks::Error::UnknownAuthMethod
                | tokio_socks::Error::InvalidAuthValues(_)
                | tokio_socks::Error::PasswordAuthFailure(_)
                | tokio_socks::Error::AuthorizationRequired
                | tokio_socks::Error::IdentdAuthFailure
                | tokio_socks::Error::InvalidUserIdAuthFailure
        );
        let msg = e.to_string();
        if is_auth {
            NetError::new(
                NetErrorCategory::Auth,
                format!("SOCKS5 代理认证失败: {msg}"),
            )
            .with_retryable(false)
        } else {
            NetError::new(
                NetErrorCategory::Network,
                format!("SOCKS5 代理连接失败: {msg}"),
            )
            .with_zero_byte_connect(true)
        }
    })
}

/// Establishes a SOCKS5 connection with remote DNS resolution (RFC 1928 / 1929),
/// hedging both TCP connect and SOCKS5 handshake under one shared `timeout` budget.
pub async fn establish_socks5(
    proxy_host: &str,
    proxy_port: u16,
    username: Option<&str>,
    password: Option<&str>,
    target_host: &str,
    target_port: u16,
    hedging: HedgingConfig,
    timeout: Duration,
) -> Result<(TcpStream, bool), NetError> {
    let username = username.map(|s| Zeroizing::new(s.to_string()));
    let password = password.map(|s| Zeroizing::new(s.to_string()));
    let target_host = target_host.to_string();
    race_hedged_connect(proxy_host, proxy_port, hedging, timeout, move |addr| {
        let username = username.clone();
        let password = password.clone();
        let target_host = target_host.clone();
        async move {
            let tcp = TcpStream::connect(addr)
                .await
                .map_err(|e| AttemptError::tcp(&e))?;
            configure_tcp_socket(&tcp);
            handshake_socks5(
                tcp,
                username.as_deref().map(String::as_str),
                password.as_deref().map(String::as_str),
                &target_host,
                target_port,
            )
            .await
            .map_err(AttemptError::proxy)
        }
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;
    use tokio::net::TcpListener;

    #[tokio::test]
    async fn http_407_proxy_auth_failure_short_circuits_hedging_on_first_attempt() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let accepts = Arc::new(AtomicUsize::new(0));
        let accepts_ref = accepts.clone();

        let server = tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else {
                    break;
                };
                accepts_ref.fetch_add(1, Ordering::SeqCst);
                tokio::spawn(async move {
                    let mut buf = [0u8; 1024];
                    let _ = sock.read(&mut buf).await;
                    let _ = sock
                        .write_all(b"HTTP/1.1 407 Proxy Authentication Required\r\n\r\n")
                        .await;
                });
            }
        });

        let err = establish_http_tunnel(
            "127.0.0.1",
            addr.port(),
            Some("Basic dXNlcjp3cm9uZw=="),
            "api.example.com",
            443,
            HedgingConfig {
                hedge_1_delay: Duration::from_millis(50),
                hedge_2_delay: Duration::from_millis(100),
                max_attempts: 3,
            },
            Duration::from_secs(2),
        )
        .await
        .expect_err("expected 407 auth failure");

        server.abort();
        assert_eq!(err.category, NetErrorCategory::Auth);
        assert!(!err.retryable);
        assert_eq!(
            accepts.load(Ordering::SeqCst),
            1,
            "407 proxy auth error must immediately abort hedging without backup attempts"
        );
    }
}
