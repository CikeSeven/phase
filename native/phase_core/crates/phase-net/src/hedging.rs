//! Weak-network connection hedging (Happy Eyeballs RFC 8305 + 3-way end-to-end race)
//! and low-latency dead-socket detection via TCP keepalive & Linux/Android `TCP_USER_TIMEOUT`.

use std::collections::HashSet;
use std::future::Future;
use std::io::ErrorKind;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use socket2::{SockRef, TcpKeepalive};
use tokio::net::{lookup_host, TcpStream};
use tokio::task::JoinSet;
use tokio::time::Instant;

use crate::error::{NetError, NetErrorCategory};
use crate::pool::format_timeout_duration;

/// Configuration for Happy Eyeballs + 3-way staggered connection hedging.
///
/// Production default fires up to 3 staggered connection attempts at T=0ms, T=1500ms,
/// and T=3500ms, immediately failing over when an earlier attempt fails quickly.
/// Tests can override delays for fast deterministic verification.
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

/// Scope of local kernel unreachability reported by a connect attempt.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UnreachableScope {
    None,
    /// Only this specific `SocketAddr` is unreachable (e.g. `EHOSTUNREACH`).
    Host,
    /// The entire address family (IPv6 or IPv4) lacks a local route (e.g. `ENETUNREACH`
    /// on Android TUN VPN with `::/0 unreachable` or `EADDRNOTAVAIL`).
    Family,
}

/// Result of a single hedged connect attempt, carrying stage depth so error selection
/// preserves the deepest diagnostic (e.g. TLS/proxy error over an IPv6 `ENETUNREACH`).
#[derive(Debug)]
pub struct AttemptError {
    pub error: NetError,
    /// Deeper stage = higher diagnostic value (0 = unreachable addr, 1 = tcp, 2 = proxy, 3 = tls).
    pub stage: u8,
    pub unreachable: UnreachableScope,
}

impl AttemptError {
    pub fn tcp(err: &std::io::Error) -> Self {
        let unreachable = classify_unreachable_io(err);
        Self {
            error: NetError::new(NetErrorCategory::Network, format!("网络连接失败: {err}"))
                .with_zero_byte_connect(true),
            stage: if unreachable != UnreachableScope::None {
                0
            } else {
                1
            },
            unreachable,
        }
    }

    pub fn proxy(error: NetError) -> Self {
        Self {
            error,
            stage: 2,
            unreachable: UnreachableScope::None,
        }
    }

    pub fn tls(error: NetError) -> Self {
        Self {
            error,
            stage: 3,
            unreachable: UnreachableScope::None,
        }
    }
}

/// Dials a raw TCP socket with RFC 8305 IPv6/IPv4 interleaving + staggered 3-way hedging.
///
/// Returns `(stream, won_by_hedge)` where `won_by_hedge` is `true` if a backup attempt
/// (attempt index >= 1) beat the initial dial.
pub async fn dial_tcp_hedged(
    host: &str,
    port: u16,
    config: HedgingConfig,
    timeout: Duration,
) -> Result<(TcpStream, bool), NetError> {
    race_hedged_connect(host, port, config, timeout, |addr| async move {
        let stream = TcpStream::connect(addr)
            .await
            .map_err(|e| AttemptError::tcp(&e))?;
        configure_tcp_socket(&stream);
        Ok(stream)
    })
    .await
}

/// Executes an end-to-end staggered hedged connection race (DNS resolved once, then up to
/// `max_attempts` parallel TCP / proxy-tunnel / TLS handshakes sharing a single `timeout` budget).
///
/// Key weak-network & Android TUN VPN guarantees:
/// - Resolves DNS once with RFC 8305 IPv6/IPv4 interleaving inside the shared `timeout` budget.
/// - Races the full transport handshake so local TUN TCP early-ACKs still benefit from hedging
///   when the upstream proxy dial or TLS handshake stalls or drops.
/// - Immediately aborts all in-flight attempts on the first success or on any non-retryable error
///   (such as TLS certificate rejection or HTTP 407 / SOCKS5 proxy auth failure).
/// - Skips locally unreachable address families (e.g. IPv6 under IPv4-only TUN) without consuming
///   effective hedge slots or skipping `hedge_1_delay`, and fails fast if all addresses are unreachable.
pub async fn race_hedged_connect<T, F, Fut>(
    host: &str,
    port: u16,
    config: HedgingConfig,
    timeout: Duration,
    attempt_fn: F,
) -> Result<(T, bool), NetError>
where
    T: Send + 'static,
    F: Fn(SocketAddr) -> Fut + Send + Sync + 'static,
    Fut: Future<Output = Result<T, AttemptError>> + Send + 'static,
{
    let deadline = Instant::now() + timeout;
    let bare = host
        .strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(host);
    let addrs = tokio::time::timeout_at(deadline, resolve_interleaved_addrs(bare, port))
        .await
        .map_err(|_| timeout_connect_error(timeout))??;

    if addrs.is_empty() {
        return Err(
            NetError::new(NetErrorCategory::Network, "无法解析目标主机地址")
                .with_zero_byte_connect(true),
        );
    }

    tokio::time::timeout_at(
        deadline,
        race_addrs_inner(addrs, config, Arc::new(attempt_fn)),
    )
    .await
    .map_err(|_| timeout_connect_error(timeout))?
}

struct AddrSelector {
    addrs: Vec<SocketAddr>,
    cursor: usize,
    unreachable_hosts: HashSet<SocketAddr>,
    v4_unreachable: bool,
    v6_unreachable: bool,
}

impl AddrSelector {
    fn new(raw_addrs: Vec<SocketAddr>) -> Self {
        let mut seen = HashSet::with_capacity(raw_addrs.len());
        let mut addrs = Vec::with_capacity(raw_addrs.len());
        for a in raw_addrs {
            if seen.insert(a) {
                addrs.push(a);
            }
        }
        Self {
            addrs,
            cursor: 0,
            unreachable_hosts: HashSet::new(),
            v4_unreachable: false,
            v6_unreachable: false,
        }
    }

    fn is_unreachable(&self, addr: &SocketAddr) -> bool {
        (addr.is_ipv6() && self.v6_unreachable)
            || (addr.is_ipv4() && self.v4_unreachable)
            || self.unreachable_hosts.contains(addr)
    }

    fn mark_unreachable(&mut self, addr: SocketAddr, scope: UnreachableScope) {
        match scope {
            UnreachableScope::None => {}
            UnreachableScope::Host => {
                self.unreachable_hosts.insert(addr);
            }
            UnreachableScope::Family => {
                if addr.is_ipv6() {
                    self.v6_unreachable = true;
                } else {
                    self.v4_unreachable = true;
                }
            }
        }
    }

    fn reachable_count(&self) -> usize {
        self.addrs.iter().filter(|a| !self.is_unreachable(a)).count()
    }

    fn pick_next(&mut self) -> Option<SocketAddr> {
        let len = self.addrs.len();
        for _ in 0..len {
            let candidate = self.addrs[self.cursor % len];
            self.cursor += 1;
            if !self.is_unreachable(&candidate) {
                return Some(candidate);
            }
        }
        None
    }
}

async fn race_addrs_inner<T, F, Fut>(
    addrs: Vec<SocketAddr>,
    config: HedgingConfig,
    attempt_fn: Arc<F>,
) -> Result<(T, bool), NetError>
where
    T: Send + 'static,
    F: Fn(SocketAddr) -> Fut + Send + Sync + 'static,
    Fut: Future<Output = Result<T, AttemptError>> + Send + 'static,
{
    let max_attempts = config.max_attempts.clamp(1, 3);
    let mut selector = AddrSelector::new(addrs);
    let max_unreachable_skips = selector.addrs.len();
    let mut set: JoinSet<(usize, SocketAddr, Result<T, AttemptError>)> = JoinSet::new();
    let mut unreachable_skips = 0usize;
    let mut best_err: Option<AttemptError> = None;

    let spawn_next = |set: &mut JoinSet<(usize, SocketAddr, Result<T, AttemptError>)>,
                      attempt_slot: usize,
                      addr: SocketAddr,
                      f: &Arc<F>| {
        let f = Arc::clone(f);
        set.spawn(async move {
            let res = f(addr).await;
            (attempt_slot, addr, res)
        });
    };

    // Launch primary attempt at T=0.
    let Some(first_addr) = selector.pick_next() else {
        return Err(
            NetError::new(NetErrorCategory::Network, "无法解析目标主机地址")
                .with_zero_byte_connect(true),
        );
    };
    spawn_next(&mut set, 0, first_addr, &attempt_fn);
    let mut effective_launched = 1usize;

    let mut hedge_base = Instant::now();
    // Cap fast-failover backoff so custom short hedge delays in tests stay fast,
    // while production single-address resets pause briefly instead of hammering in a tight loop.
    let single_addr_backoff = config
        .hedge_1_delay
        .min(Duration::from_millis(120))
        .max(Duration::from_millis(15));

    loop {
        let has_reachable = selector.reachable_count() > 0;
        let next_deadline = if effective_launched < max_attempts && has_reachable {
            let delay = if effective_launched <= 1 {
                config.hedge_1_delay
            } else {
                config.hedge_2_delay
            };
            Some(hedge_base + delay)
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
            // Hedge timer fired before earlier attempts finished: launch backup attempt.
            None => {
                if effective_launched < max_attempts {
                    if let Some(addr) = selector.pick_next() {
                        spawn_next(&mut set, effective_launched, addr, &attempt_fn);
                        effective_launched += 1;
                    }
                }
            }
            // All launched attempts finished with error.
            Some(None) => {
                if effective_launched < max_attempts {
                    if let Some(next_addr) = selector.pick_next() {
                        if selector.reachable_count() <= 1 {
                            tokio::time::sleep(single_addr_backoff).await;
                        }
                        if effective_launched == 0 {
                            hedge_base = Instant::now();
                        }
                        spawn_next(&mut set, effective_launched, next_addr, &attempt_fn);
                        effective_launched += 1;
                        continue;
                    }
                }
                return Err(best_err.map(|e| e.error).unwrap_or_else(|| {
                    NetError::new(NetErrorCategory::Network, "网络连接失败: 所有连接尝试均失败")
                        .with_zero_byte_connect(true)
                }));
            }
            // One attempt succeeded end-to-end.
            Some(Some(Ok((attempt_slot, _addr, Ok(conn))))) => {
                set.abort_all();
                return Ok((conn, attempt_slot > 0));
            }
            // One attempt failed.
            Some(Some(Ok((_attempt_slot, addr, Err(err))))) => {
                // Fatal non-retryable failures (certificate rejected, proxy 407/SOCKS5 auth,
                // invalid config) must abort all hedges immediately without further probing.
                if !err.error.retryable {
                    set.abort_all();
                    return Err(err.error);
                }

                let was_unreachable = err.unreachable != UnreachableScope::None;
                if was_unreachable {
                    selector.mark_unreachable(addr, err.unreachable);
                }

                let replace = match &best_err {
                    None => true,
                    Some(prev) => err.stage >= prev.stage,
                };
                if replace {
                    best_err = Some(err);
                }

                // Local kernel unreachability (e.g. IPv6 `::/0 unreachable` on Android TUN)
                // should not consume a real network hedge slot when reachable alternatives exist.
                if was_unreachable
                    && selector.reachable_count() > 0
                    && unreachable_skips < max_unreachable_skips
                {
                    unreachable_skips += 1;
                    effective_launched = effective_launched.saturating_sub(1);
                }

                // Fast-failover when nothing else is in flight.
                if set.is_empty() {
                    if effective_launched < max_attempts {
                        if let Some(next_addr) = selector.pick_next() {
                            if !was_unreachable && next_addr == addr {
                                tokio::time::sleep(single_addr_backoff).await;
                            }
                            if effective_launched == 0 {
                                // First actually-routable attempt starts fresh so it keeps full
                                // `hedge_1_delay` / `hedge_2_delay` cadence.
                                hedge_base = Instant::now();
                            }
                            spawn_next(&mut set, effective_launched, next_addr, &attempt_fn);
                            effective_launched += 1;
                            continue;
                        }
                    }
                    // All addresses locally unreachable (e.g. airplane mode) or budget exhausted.
                    return Err(best_err.map(|e| e.error).unwrap_or_else(|| {
                        NetError::new(
                            NetErrorCategory::Network,
                            "网络连接失败: 所有连接尝试均失败",
                        )
                        .with_zero_byte_connect(true)
                    }));
                }
            }
            Some(Some(Err(_join_err))) => {}
        }
    }
}

fn timeout_connect_error(timeout: Duration) -> NetError {
    NetError::new(
        NetErrorCategory::Timeout,
        format!("连接超时（{}）", format_timeout_duration(timeout)),
    )
    .with_zero_byte_connect(true)
}

fn classify_unreachable_io(err: &std::io::Error) -> UnreachableScope {
    match err.kind() {
        ErrorKind::NetworkUnreachable | ErrorKind::AddrNotAvailable => {
            return UnreachableScope::Family;
        }
        ErrorKind::HostUnreachable => return UnreachableScope::Host,
        _ => {}
    }
    #[cfg(unix)]
    if let Some(code) = err.raw_os_error() {
        // ENETUNREACH = 101 (Linux/Android) / 51 (macOS), EADDRNOTAVAIL = 99 / 49
        if matches!(code, 101 | 99 | 51 | 49) {
            return UnreachableScope::Family;
        }
        // EHOSTUNREACH = 113 (Linux/Android) / 65 (macOS)
        if matches!(code, 113 | 65) {
            return UnreachableScope::Host;
        }
    }
    UnreachableScope::None
}

/// Resolves DNS and interleaves IPv6 and IPv4 addresses (Happy Eyeballs RFC 8305).
pub async fn resolve_interleaved_addrs(host: &str, port: u16) -> Result<Vec<SocketAddr>, NetError> {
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

/// Applies mobile weak-network TCP tuning:
/// - `TCP_NODELAY` for instant TLS handshake & SSE frame delivery.
/// - TCP keepalive (`15s` idle, `5s` interval, `3` probes -> ~30s dead-link detection vs Linux's 110s default).
/// - Linux/Android `TCP_USER_TIMEOUT = 30s` (`>= TCP_KEEPIDLE + TCP_KEEPINTVL * TCP_KEEPCNT`),
///   preserving all 3 keepalive probes on weak cellular links while still failing black-holed writes
///   in 30s instead of Linux's ~15-minute `tcp_retries2` default.
pub fn configure_tcp_socket(stream: &TcpStream) {
    let _ = stream.set_nodelay(true);
    let sock = SockRef::from(stream);
    let ka = TcpKeepalive::new()
        .with_time(Duration::from_secs(15))
        .with_interval(Duration::from_secs(5))
        .with_retries(3);
    let _ = sock.set_tcp_keepalive(&ka);
    #[cfg(any(target_os = "linux", target_os = "android"))]
    let _ = sock.set_tcp_user_timeout(Some(Duration::from_secs(30)));
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[tokio::test]
    async fn race_hedged_aborts_immediately_on_non_retryable_error() {
        let calls = Arc::new(AtomicUsize::new(0));
        let calls_ref = calls.clone();
        let res: Result<((), bool), NetError> = race_hedged_connect(
            "127.0.0.1",
            443,
            HedgingConfig {
                hedge_1_delay: Duration::from_millis(50),
                hedge_2_delay: Duration::from_millis(100),
                max_attempts: 3,
            },
            Duration::from_secs(2),
            move |_addr| {
                let c = calls_ref.clone();
                async move {
                    c.fetch_add(1, Ordering::SeqCst);
                    Err(AttemptError::tls(
                        NetError::new(NetErrorCategory::Network, "证书验证失败: revoked")
                            .with_retryable(false)
                            .with_zero_byte_connect(false),
                    ))
                }
            },
        )
        .await;

        let err = res.expect_err("expected fatal cert failure");
        assert!(!err.retryable);
        assert_eq!(
            calls.load(Ordering::SeqCst),
            1,
            "non-retryable error must not trigger backup hedge attempts"
        );
    }

    #[tokio::test]
    async fn race_skips_unreachable_v6_family_preserves_full_v4_hedging_and_deepest_error() {
        let v6_a = SocketAddr::new(IpAddr::V6(Ipv6Addr::new(0x2001, 0xdb8, 0, 0, 0, 0, 0, 1)), 443);
        let v6_b = SocketAddr::new(IpAddr::V6(Ipv6Addr::new(0x2001, 0xdb8, 0, 0, 0, 0, 0, 2)), 443);
        let v4_a = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(192, 0, 2, 1)), 443);
        let v4_b = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(192, 0, 2, 2)), 443);
        let tried = Arc::new(std::sync::Mutex::new(Vec::<SocketAddr>::new()));
        let tried_ref = tried.clone();

        let res: Result<((), bool), NetError> = race_addrs_inner(
            vec![v6_a, v4_a, v6_b, v4_b],
            HedgingConfig {
                hedge_1_delay: Duration::from_millis(30),
                hedge_2_delay: Duration::from_millis(60),
                max_attempts: 3,
            },
            Arc::new(move |addr| {
                let tried = tried_ref.clone();
                async move {
                    tried.lock().unwrap().push(addr);
                    if addr.is_ipv6() {
                        Err(AttemptError {
                            error: NetError::new(
                                NetErrorCategory::Network,
                                "网络连接失败: network unreachable",
                            )
                            .with_zero_byte_connect(true),
                            stage: 0,
                            unreachable: UnreachableScope::Family,
                        })
                    } else {
                        Err(AttemptError::tls(
                            NetError::new(
                                NetErrorCategory::Network,
                                "安全连接在握手阶段中断（网络波动或代理超时）: tls handshake eof",
                            )
                            .with_zero_byte_connect(true),
                        ))
                    }
                }
            }),
        )
        .await;

        let err = res.expect_err("expected failure");
        assert!(
            err.message.contains("tls handshake eof"),
            "must preserve deepest TLS error instead of unreachable v6 error, got: {}",
            err.message
        );
        let log = tried.lock().unwrap().clone();
        assert_eq!(
            log,
            vec![v6_a, v4_a, v4_b, v4_a],
            "v6_b must be skipped after IPv6 family unreachable, and IPv4 must still get all 3 hedge attempts"
        );
    }

    #[tokio::test]
    async fn race_preserves_hedge_1_delay_for_v4_after_instant_v6_unreachable() {
        let v6 = SocketAddr::new(IpAddr::V6(Ipv6Addr::new(0x2001, 0xdb8, 0, 0, 0, 0, 0, 1)), 443);
        let v4_a = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(192, 0, 2, 1)), 443);
        let v4_b = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(192, 0, 2, 2)), 443);
        let started = Instant::now();

        let (winner, won_by_hedge) = race_addrs_inner(
            vec![v6, v4_a, v4_b],
            HedgingConfig {
                hedge_1_delay: Duration::from_millis(50),
                hedge_2_delay: Duration::from_millis(800),
                max_attempts: 3,
            },
            Arc::new(move |addr: SocketAddr| async move {
                if addr.is_ipv6() {
                    Err(AttemptError {
                        error: NetError::new(
                            NetErrorCategory::Network,
                            "网络连接失败: network unreachable",
                        )
                        .with_zero_byte_connect(true),
                        stage: 0,
                        unreachable: UnreachableScope::Family,
                    })
                } else if addr == v4_a {
                    // Primary IPv4 hangs (e.g. TUN proxy blackhole).
                    tokio::time::sleep(Duration::from_secs(5)).await;
                    Err(AttemptError::tls(
                        NetError::new(NetErrorCategory::Network, "tls handshake eof")
                            .with_zero_byte_connect(true),
                    ))
                } else {
                    Ok("v4-hedge-1-won")
                }
            }),
        )
        .await
        .expect("v4 backup hedge must win at hedge_1_delay");

        assert_eq!(winner, "v4-hedge-1-won");
        assert!(won_by_hedge);
        assert!(
            started.elapsed() < Duration::from_millis(400),
            "must fire at hedge_1_delay (50ms), not jump to hedge_2_delay (800ms), took {:?}",
            started.elapsed()
        );
    }

    #[tokio::test]
    async fn race_fails_fast_when_all_addresses_are_locally_unreachable() {
        let v6 = SocketAddr::new(IpAddr::V6(Ipv6Addr::new(0x2001, 0xdb8, 0, 0, 0, 0, 0, 1)), 443);
        let v4 = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(192, 0, 2, 1)), 443);
        let calls = Arc::new(AtomicUsize::new(0));
        let calls_ref = calls.clone();

        let err: NetError = race_addrs_inner::<(), _, _>(
            vec![v6, v4],
            HedgingConfig {
                hedge_1_delay: Duration::from_millis(200),
                hedge_2_delay: Duration::from_millis(400),
                max_attempts: 3,
            },
            Arc::new(move |_addr| {
                let c = calls_ref.clone();
                async move {
                    c.fetch_add(1, Ordering::SeqCst);
                    Err(AttemptError {
                        error: NetError::new(
                            NetErrorCategory::Network,
                            "网络连接失败: network unreachable",
                        )
                        .with_zero_byte_connect(true),
                        stage: 0,
                        unreachable: UnreachableScope::Family,
                    })
                }
            }),
        )
        .await
        .expect_err("all unreachable must fail fast");

        assert_eq!(err.category, NetErrorCategory::Network);
        assert_eq!(
            calls.load(Ordering::SeqCst),
            2,
            "must stop immediately once both IPv6 and IPv4 families are marked unreachable"
        );
    }

    #[tokio::test]
    async fn race_hedged_beats_stalled_primary_when_backup_finishes_full_handshake() {
        let counter = Arc::new(AtomicUsize::new(0));
        let counter_ref = counter.clone();
        let started = Instant::now();

        let (val, won_by_hedge) = race_hedged_connect(
            "127.0.0.1",
            443,
            HedgingConfig {
                hedge_1_delay: Duration::from_millis(40),
                hedge_2_delay: Duration::from_millis(120),
                max_attempts: 3,
            },
            Duration::from_secs(2),
            move |_addr| {
                let c = counter_ref.clone();
                async move {
                    let n = c.fetch_add(1, Ordering::SeqCst);
                    if n == 0 {
                        // Simulate TUN local TCP ACK followed by hung upstream dial / TLS ClientHello loss.
                        tokio::time::sleep(Duration::from_secs(5)).await;
                        return Err(AttemptError::tls(
                            NetError::new(NetErrorCategory::Network, "tls handshake eof")
                                .with_zero_byte_connect(true),
                        ));
                    }
                    Ok("backup-tls-ready")
                }
            },
        )
        .await
        .expect("backup hedge must win");

        assert_eq!(val, "backup-tls-ready");
        assert!(won_by_hedge);
        assert!(started.elapsed() < Duration::from_millis(500));
    }

    #[tokio::test]
    async fn race_continues_in_flight_backup_after_primary_late_eof() {
        let counter = Arc::new(AtomicUsize::new(0));
        let counter_ref = counter.clone();

        let (val, won_by_hedge) = race_hedged_connect(
            "127.0.0.1",
            443,
            HedgingConfig {
                hedge_1_delay: Duration::from_millis(30),
                hedge_2_delay: Duration::from_millis(200),
                max_attempts: 3,
            },
            Duration::from_secs(2),
            move |_addr| {
                let c = counter_ref.clone();
                async move {
                    let n = c.fetch_add(1, Ordering::SeqCst);
                    if n == 0 {
                        // Primary dies with late EOF (e.g. proxy 5s dial timeout closing TUN socket).
                        tokio::time::sleep(Duration::from_millis(80)).await;
                        Err(AttemptError::tls(
                            NetError::new(NetErrorCategory::Network, "tls handshake eof")
                                .with_zero_byte_connect(true),
                        ))
                    } else {
                        // Backup launched at T=30ms completes shortly after primary dies.
                        tokio::time::sleep(Duration::from_millis(100)).await;
                        Ok("recovered-in-flight")
                    }
                }
            },
        )
        .await
        .expect("in-flight backup must recover after primary late EOF");

        assert_eq!(val, "recovered-in-flight");
        assert!(won_by_hedge);
    }
}
