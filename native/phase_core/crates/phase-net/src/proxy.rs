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
use crate::hedging::{dial_tcp_hedged, HedgingConfig};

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

/// Establishes an HTTP `CONNECT` tunnel through an HTTP proxy to `target_host:target_port`.
pub async fn establish_http_tunnel(
    proxy_host: &str,
    proxy_port: u16,
    auth_header: Option<&str>,
    target_host: &str,
    target_port: u16,
    hedging: HedgingConfig,
    timeout: Duration,
) -> Result<(TcpStream, bool), NetError> {
    let (mut stream, hedged_win) = dial_tcp_hedged(proxy_host, proxy_port, hedging, timeout).await?;
    let authority = format!("{}:{}", format_authority_host(target_host), target_port);
    let mut req = format!(
        "CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\nProxy-Connection: Keep-Alive\r\n"
    );
    if let Some(auth) = auth_header {
        req.push_str("Proxy-Authorization: ");
        req.push_str(auth);
        req.push_str("\r\n");
    }
    req.push_str("\r\n");

    let tunnel_fut = async {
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
        Ok(())
    };

    tokio::time::timeout(timeout, tunnel_fut)
        .await
        .map_err(|_| {
            NetError::new(NetErrorCategory::Timeout, "HTTP 代理隧道建立超时")
                .with_zero_byte_connect(true)
        })??;
    Ok((stream, hedged_win))
}

/// Establishes a SOCKS5 connection with remote DNS resolution (RFC 1928 / 1929).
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
    let (tcp, hedged_win) = dial_tcp_hedged(proxy_host, proxy_port, hedging, timeout).await?;
    let target = (strip_brackets(target_host).to_string(), target_port);
    let fut = async {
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
            let msg = e.to_string();
            let is_auth = msg.to_ascii_lowercase().contains("auth");
            if is_auth {
                NetError::new(NetErrorCategory::Auth, format!("SOCKS5 代理认证失败: {msg}"))
                    .with_retryable(false)
            } else {
                NetError::new(
                    NetErrorCategory::Network,
                    format!("SOCKS5 代理连接失败: {msg}"),
                )
                .with_zero_byte_connect(true)
            }
        })
    };
    let inner = tokio::time::timeout(timeout, fut)
        .await
        .map_err(|_| {
            NetError::new(NetErrorCategory::Timeout, "SOCKS5 代理握手超时")
                .with_zero_byte_connect(true)
        })??;
    Ok((inner, hedged_win))
}
