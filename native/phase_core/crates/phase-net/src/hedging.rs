use std::net::SocketAddr;
use std::time::Duration;

use socket2::{SockRef, TcpKeepalive};
use tokio::net::{lookup_host, TcpStream};
use tokio::task::JoinSet;

use crate::error::{NetError, NetErrorCategory};

/// Configuration for Happy Eyeballs + 3-way TCP connection hedging.
///
/// Production default fires up to 3 staggered connection attempts at T=0ms, T=1500ms,
/// and T=3500ms, immediately launching the next attempt if an earlier attempt receives
/// an immediate RST/refusal. Tests can override delays for fast deterministic verification.
#[derive(Debug, Clone, Copy)]
pub struct HedgingConfig {
    pub hedge_1_delay: Duration,
    pub hedge_2_delay: Duration,
    pub max_attempts: usize,
}

impl Default for HedgingConfig {
    fn default() -> Self {
        Self {
            hedge_1_delay: Duration::from_millis(1500),
            hedge_2_delay: Duration::from_millis(3500),
            max_attempts: 3,
        }
    }
}

/// Dials a TCP socket with RFC 8305 IPv6/IPv4 interleaving + staggered 3-way hedging.
///
/// Returns `(stream, won_by_hedge)` where `won_by_hedge` is `true` if a backup attempt
/// (attempt index >= 1) beat the initial dial.
pub async fn dial_tcp_hedged(
    host: &str,
    port: u16,
    config: HedgingConfig,
    timeout: Duration,
) -> Result<(TcpStream, bool), NetError> {
    tokio::time::timeout(timeout, dial_tcp_hedged_inner(host, port, config))
        .await
        .map_err(|_| {
            NetError::new(
                NetErrorCategory::Timeout,
                format!("连接超时（{}ms）", timeout.as_millis()),
            )
            .with_zero_byte_connect(true)
        })?
}

async fn dial_tcp_hedged_inner(
    host: &str,
    port: u16,
    config: HedgingConfig,
) -> Result<(TcpStream, bool), NetError> {
    let bare = host
        .strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(host);
    let addrs = resolve_interleaved_addrs(bare, port).await?;
    if addrs.is_empty() {
        return Err(NetError::new(
            NetErrorCategory::Network,
            "无法解析目标主机地址",
        )
        .with_zero_byte_connect(true));
    }

    let max_attempts = config.max_attempts.clamp(1, 3);
    let mut set: JoinSet<(usize, std::io::Result<TcpStream>)> = JoinSet::new();
    let mut launched = 0usize;
    let mut last_err: Option<std::io::Error> = None;

    let spawn_next = |set: &mut JoinSet<(usize, std::io::Result<TcpStream>)>,
                      attempt_idx: usize,
                      addrs: &[SocketAddr]| {
        let addr = addrs[attempt_idx % addrs.len()];
        set.spawn(async move {
            let res = TcpStream::connect(addr).await;
            (attempt_idx, res)
        });
    };

    // Launch primary attempt at T=0.
    spawn_next(&mut set, 0, &addrs);
    launched += 1;

    let start = tokio::time::Instant::now();
    loop {
        let next_deadline = if launched < max_attempts {
            let delay = if launched == 1 {
                config.hedge_1_delay
            } else {
                config.hedge_2_delay
            };
            Some(start + delay)
        } else {
            None
        };

        let result = match next_deadline {
            Some(deadline) => {
                tokio::select! {
                    biased;
                    joined = set.join_next() => Some(joined),
                    _ = tokio::time::sleep_until(deadline) => None,
                }
            }
            None => Some(set.join_next().await),
        };

        match result {
            // Hedge timer fired before earlier attempts finished: launch backup attempt!
            None => {
                if launched < max_attempts {
                    spawn_next(&mut set, launched, &addrs);
                    launched += 1;
                }
            }
            // All launched attempts finished with error.
            Some(None) => {
                if launched < max_attempts {
                    // Launch remaining backup immediately after fast failure (tiny yield on single IP).
                    if addrs.len() == 1 {
                        tokio::time::sleep(Duration::from_millis(15)).await;
                    }
                    spawn_next(&mut set, launched, &addrs);
                    launched += 1;
                    continue;
                }
                let detail = last_err
                    .map(|e| e.to_string())
                    .unwrap_or_else(|| "所有连接尝试均失败".to_string());
                return Err(NetError::new(
                    NetErrorCategory::Network,
                    format!("网络连接失败: {detail}"),
                )
                .with_zero_byte_connect(true));
            }
            // One attempt resolved.
            Some(Some(Ok((attempt_idx, Ok(stream))))) => {
                // Abort slower losing attempts cleanly.
                set.abort_all();
                configure_tcp_socket(&stream);
                return Ok((stream, attempt_idx > 0));
            }
            Some(Some(Ok((_attempt_idx, Err(err))))) => {
                last_err = Some(err);
                // Fast-failover: if no other attempt is currently in flight and we have budget,
                // launch the next attempt immediately instead of waiting for the full hedge timer.
                if set.is_empty() && launched < max_attempts {
                    if addrs.len() == 1 {
                        tokio::time::sleep(Duration::from_millis(15)).await;
                    }
                    spawn_next(&mut set, launched, &addrs);
                    launched += 1;
                }
            }
            Some(Some(Err(_join_err))) => {}
        }
    }
}

/// Resolves DNS and interleaves IPv6 and IPv4 addresses (Happy Eyeballs RFC 8305).
async fn resolve_interleaved_addrs(host: &str, port: u16) -> Result<Vec<SocketAddr>, NetError> {
    if let Ok(ip) = host.parse::<std::net::IpAddr>() {
        return Ok(vec![SocketAddr::new(ip, port)]);
    }
    let iter = lookup_host((host, port)).await.map_err(|e| {
        NetError::new(NetErrorCategory::Network, format!("域名解析失败: {e}"))
            .with_zero_byte_connect(true)
    })?;
    let mut v4 = Vec::new();
    let mut v6 = Vec::new();
    for addr in iter {
        if addr.is_ipv4() {
            v4.push(addr);
        } else {
            v6.push(addr);
        }
    }
    // Interleave IPv6 + IPv4 so hedged attempts naturally span both address families.
    let mut out = Vec::with_capacity(v4.len() + v6.len());
    let mut i4 = v4.into_iter();
    let mut i6 = v6.into_iter();
    loop {
        let a = i6.next();
        let b = i4.next();
        if a.is_none() && b.is_none() {
            break;
        }
        if let Some(x) = a {
            out.push(x);
        }
        if let Some(x) = b {
            out.push(x);
        }
    }
    Ok(out)
}

fn configure_tcp_socket(stream: &TcpStream) {
    let _ = stream.set_nodelay(true);
    let sock = SockRef::from(stream);
    let ka = TcpKeepalive::new()
        .with_time(Duration::from_secs(20))
        .with_interval(Duration::from_secs(10));
    let _ = sock.set_tcp_keepalive(&ka);
}
