//! Process-wide rustls TLS configuration with weak-network resilience:
//! - On Android, wraps `AndroidPlatformVerifier` (Android `AndroidCAStore` +
//!   `X509TrustManagerExtensions`, supporting system CAs, user/enterprise CAs, and offline
//!   stapled OCSP checks without synchronous online HTTP CRL downloads) with:
//!   1. `tokio::task::block_in_place` isolation so synchronous JNI trust-store calls never starve
//!      Tokio async worker threads or delay cancellation/timeouts.
//!   2. A bounded short-TTL (3 min) verified-chain cache keyed by exact
//!      `(normalized_server_name, cert_chain_der)` with wall-clock jump protection, bypassing cache
//!      when OCSP stapling is present and always performing full per-handshake signature verification.
//! - On non-Android targets, uses bundled `webpki-roots` with ALPN `h2` + `http/1.1`.

#[cfg(any(target_os = "android", test))]
use std::num::NonZeroUsize;
#[cfg(any(target_os = "android", test))]
use std::sync::Mutex;
use std::sync::{Arc, OnceLock, RwLock};
#[cfg(any(target_os = "android", test))]
use std::time::{Duration, Instant};

#[cfg(any(target_os = "android", test))]
use lru::LruCache;
#[cfg(any(target_os = "android", test))]
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
#[cfg(any(target_os = "android", test))]
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, RootCertStore};
#[cfg(any(target_os = "android", test))]
use rustls::{DigitallySignedStruct, Error as TlsError, SignatureScheme};

static TLS_CONFIG: OnceLock<RwLock<Arc<ClientConfig>>> = OnceLock::new();
static CRYPTO_PROVIDER_INIT: OnceLock<()> = OnceLock::new();

#[cfg(any(target_os = "android", test))]
const VERIFIED_CERT_CACHE_CAPACITY: usize = 64;
#[cfg(target_os = "android")]
const VERIFIED_CERT_CACHE_TTL: Duration = Duration::from_secs(180);
#[cfg(any(target_os = "android", test))]
const MAX_CLOCK_BACKWARD_SKEW_SECS: u64 = 60;

#[cfg(any(target_os = "android", test))]
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct VerifiedCertKey {
    server_name: String,
    cert_chain_der: Vec<Vec<u8>>,
}

#[cfg(any(target_os = "android", test))]
#[derive(Debug, Clone, Copy)]
struct VerifiedCacheEntry {
    verified_mono: Instant,
    verified_unix_secs: u64,
}

/// Wraps a platform [ServerCertVerifier] with blocking-thread isolation and a bounded short-TTL
/// cache of verified `(normalized_server_name, exact_cert_chain)` pairs.
///
/// Security invariants:
/// - Only successful verifications without OCSP staple are cached; rejections are never cached.
/// - When the server presents an OCSP staple (`!ocsp_response.is_empty()`), delegates directly to
///   the inner verifier (local OCSP check with no CRL fetch) so stapled revocations are always honored.
/// - Keys compare normalized hostnames and exact DER byte sequences of the entire presented chain.
/// - Cache hits validate both monotonic TTL and wall-clock drift (`UnixTime`).
/// - Handshake signature checks (`verify_tls12_signature` / `verify_tls13_signature`) always
///   delegate directly to the inner verifier on every connection.
#[cfg(any(target_os = "android", test))]
#[derive(Debug)]
pub(crate) struct ResilientCertVerifier {
    inner: Arc<dyn ServerCertVerifier>,
    cache: Mutex<LruCache<VerifiedCertKey, VerifiedCacheEntry>>,
    ttl: Duration,
    isolate_blocking: bool,
}

#[cfg(any(target_os = "android", test))]
impl ResilientCertVerifier {
    pub(crate) fn new(
        inner: Arc<dyn ServerCertVerifier>,
        ttl: Duration,
        isolate_blocking: bool,
    ) -> Self {
        Self {
            inner,
            cache: Mutex::new(LruCache::new(
                NonZeroUsize::new(VERIFIED_CERT_CACHE_CAPACITY).unwrap(),
            )),
            ttl,
            isolate_blocking,
        }
    }

    fn cache_key(
        server_name: &ServerName<'_>,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
    ) -> VerifiedCertKey {
        let normalized_host = server_name
            .to_str()
            .trim_end_matches('.')
            .to_ascii_lowercase();
        let mut chain = Vec::with_capacity(1 + intermediates.len());
        chain.push(end_entity.as_ref().to_vec());
        for cert in intermediates {
            chain.push(cert.as_ref().to_vec());
        }
        VerifiedCertKey {
            server_name: normalized_host,
            cert_chain_der: chain,
        }
    }

    fn check_cache(&self, key: &VerifiedCertKey, mono_now: Instant, wall_now: UnixTime) -> bool {
        if self.ttl.is_zero() {
            return false;
        }
        let Ok(mut guard) = self.cache.lock() else {
            return false;
        };
        if let Some(&entry) = guard.get(key) {
            let mono_valid = mono_now.saturating_duration_since(entry.verified_mono) < self.ttl;
            let wall_secs = wall_now.as_secs();
            let max_wall_advance = self.ttl.as_secs().max(1);
            let wall_valid = if wall_secs >= entry.verified_unix_secs {
                wall_secs - entry.verified_unix_secs < max_wall_advance
            } else {
                entry.verified_unix_secs - wall_secs <= MAX_CLOCK_BACKWARD_SKEW_SECS
            };
            if mono_valid && wall_valid {
                return true;
            }
            guard.pop(key);
        }
        false
    }

    fn insert_cache(&self, key: VerifiedCertKey, mono_now: Instant, wall_now: UnixTime) {
        if self.ttl.is_zero() {
            return;
        }
        if let Ok(mut guard) = self.cache.lock() {
            guard.put(
                key,
                VerifiedCacheEntry {
                    verified_mono: mono_now,
                    verified_unix_secs: wall_now.as_secs(),
                },
            );
        }
    }
}

#[cfg(any(target_os = "android", test))]
impl ServerCertVerifier for ResilientCertVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp_response: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, TlsError> {
        let can_cache = ocsp_response.is_empty();
        let key = if can_cache {
            let k = Self::cache_key(server_name, end_entity, intermediates);
            if self.check_cache(&k, Instant::now(), now) {
                return Ok(ServerCertVerified::assertion());
            }
            Some(k)
        } else {
            None
        };

        let run_verify = || {
            self.inner.verify_server_cert(
                end_entity,
                intermediates,
                server_name,
                ocsp_response,
                now,
            )
        };

        let result = if self.isolate_blocking {
            match tokio::runtime::Handle::try_current() {
                Ok(handle)
                    if handle.runtime_flavor() == tokio::runtime::RuntimeFlavor::MultiThread =>
                {
                    tokio::task::block_in_place(run_verify)
                }
                _ => run_verify(),
            }
        } else {
            run_verify()
        };

        if result.is_ok() {
            if let Some(k) = key {
                // Re-capture monotonic timestamp after potentially slow online CRL fetch.
                self.insert_cache(k, Instant::now(), now);
            }
        }
        result
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        self.inner.verify_tls12_signature(message, cert, dss)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        self.inner.verify_tls13_signature(message, cert, dss)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.inner.supported_verify_schemes()
    }
}

#[allow(deprecated)]
fn ensure_crypto_provider() {
    CRYPTO_PROVIDER_INIT.get_or_init(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
    });
}

#[cfg(not(target_os = "android"))]
fn build_webpki_config() -> Arc<ClientConfig> {
    ensure_crypto_provider();
    let mut root_store = RootCertStore::empty();
    root_store.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    let mut cfg = ClientConfig::builder()
        .with_root_certificates(root_store)
        .with_no_client_auth();
    cfg.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
    Arc::new(cfg)
}

#[cfg(target_os = "android")]
fn build_webpki_config() -> Arc<ClientConfig> {
    ensure_crypto_provider();
    let mut cfg = ClientConfig::builder()
        .with_root_certificates(RootCertStore::empty())
        .with_no_client_auth();
    cfg.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
    Arc::new(cfg)
}

#[cfg(target_os = "android")]
#[allow(deprecated)]
fn build_platform_config() -> Option<Arc<ClientConfig>> {
    use crate::android_tls::AndroidPlatformVerifier;
    ensure_crypto_provider();
    let provider = rustls::crypto::CryptoProvider::get_default()
        .cloned()
        .unwrap_or_else(|| Arc::new(rustls::crypto::ring::default_provider()));
    let inner = Arc::new(AndroidPlatformVerifier::new(provider.clone())?);
    let resilient = Arc::new(ResilientCertVerifier::new(
        inner,
        VERIFIED_CERT_CACHE_TTL,
        true,
    ));
    let mut cfg = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .ok()?
        .dangerous()
        .with_custom_certificate_verifier(resilient)
        .with_no_client_auth();
    cfg.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
    Some(Arc::new(cfg))
}

#[cfg(not(target_os = "android"))]
fn build_platform_config() -> Option<Arc<ClientConfig>> {
    None
}

/// Returns the shared process-wide rustls `ClientConfig` (ALPN h2 + http/1.1).
///
/// On Android, after `init_android_tls()` + `refresh_platform_tls()` are invoked from
/// `PhaseApplication.onCreate()` JNI initialization, this automatically uses
/// `AndroidPlatformVerifier` wrapped in [ResilientCertVerifier]. Elsewhere, it uses bundled
/// `webpki-roots`.
pub fn shared_tls_config() -> Arc<ClientConfig> {
    let lock = TLS_CONFIG.get_or_init(|| {
        let initial = build_platform_config().unwrap_or_else(build_webpki_config);
        RwLock::new(initial)
    });
    lock.read().unwrap().clone()
}

/// Rebuilds the process-wide TLS configuration after Android `init_android_tls`
/// has captured the `JavaVM` and `AndroidCertificateVerifier` class reference from JNI.
pub fn refresh_platform_tls() {
    if let Some(cfg) = build_platform_config() {
        let lock = TLS_CONFIG.get_or_init(|| RwLock::new(cfg.clone()));
        if let Ok(mut guard) = lock.write() {
            *guard = cfg;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustls::CertificateError;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

    #[derive(Debug)]
    struct CountingVerifier {
        cert_calls: AtomicUsize,
        should_accept: AtomicBool,
    }

    impl CountingVerifier {
        fn new(accept: bool) -> Self {
            Self {
                cert_calls: AtomicUsize::new(0),
                should_accept: AtomicBool::new(accept),
            }
        }
    }

    impl ServerCertVerifier for CountingVerifier {
        fn verify_server_cert(
            &self,
            _end_entity: &CertificateDer<'_>,
            _intermediates: &[CertificateDer<'_>],
            _server_name: &ServerName<'_>,
            _ocsp_response: &[u8],
            _now: UnixTime,
        ) -> Result<ServerCertVerified, TlsError> {
            self.cert_calls.fetch_add(1, Ordering::SeqCst);
            if self.should_accept.load(Ordering::SeqCst) {
                Ok(ServerCertVerified::assertion())
            } else {
                Err(TlsError::InvalidCertificate(CertificateError::Revoked))
            }
        }

        fn verify_tls12_signature(
            &self,
            _message: &[u8],
            _cert: &CertificateDer<'_>,
            _dss: &DigitallySignedStruct,
        ) -> Result<HandshakeSignatureValid, TlsError> {
            Ok(HandshakeSignatureValid::assertion())
        }

        fn verify_tls13_signature(
            &self,
            _message: &[u8],
            _cert: &CertificateDer<'_>,
            _dss: &DigitallySignedStruct,
        ) -> Result<HandshakeSignatureValid, TlsError> {
            Ok(HandshakeSignatureValid::assertion())
        }

        fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
            vec![SignatureScheme::ECDSA_NISTP256_SHA256]
        }
    }

    #[test]
    fn resilient_verifier_normalizes_host_checks_wall_clock_and_bypasses_ocsp() {
        let inner = Arc::new(CountingVerifier::new(true));
        let verifier = ResilientCertVerifier::new(inner.clone(), Duration::from_secs(60), false);
        let cert_a = CertificateDer::from(vec![1u8, 2, 3]);
        let cert_b = CertificateDer::from(vec![4u8, 5, 6]);
        let host_a = ServerName::try_from("api.example.com").unwrap();
        let host_a_fqdn = ServerName::try_from("API.EXAMPLE.COM.").unwrap();
        let host_b = ServerName::try_from("other.example.com").unwrap();
        let base_time = UnixTime::since_unix_epoch(Duration::from_secs(1_700_000_000));

        // First call verifies through inner verifier; normalized host (case + trailing dot) hits cache.
        verifier
            .verify_server_cert(&cert_a, &[], &host_a, &[], base_time)
            .unwrap();
        verifier
            .verify_server_cert(&cert_a, &[], &host_a_fqdn, &[], base_time)
            .unwrap();
        assert_eq!(inner.cert_calls.load(Ordering::SeqCst), 1);

        // Non-empty OCSP staple always delegates directly to inner verifier.
        verifier
            .verify_server_cert(&cert_a, &[], &host_a, b"ocsp-staple", base_time)
            .unwrap();
        assert_eq!(inner.cert_calls.load(Ordering::SeqCst), 2);

        // Wall-clock forward jump beyond TTL invalidates cache entry.
        let jumped_time = UnixTime::since_unix_epoch(Duration::from_secs(1_700_000_120));
        verifier
            .verify_server_cert(&cert_a, &[], &host_a, &[], jumped_time)
            .unwrap();
        assert_eq!(inner.cert_calls.load(Ordering::SeqCst), 3);

        // Different hostname or different certificate chain must bypass cache and verify again.
        verifier
            .verify_server_cert(&cert_a, &[], &host_b, &[], jumped_time)
            .unwrap();
        verifier
            .verify_server_cert(&cert_b, &[], &host_a, &[], jumped_time)
            .unwrap();
        assert_eq!(inner.cert_calls.load(Ordering::SeqCst), 5);

        // Rejections must never be cached.
        inner.should_accept.store(false, Ordering::SeqCst);
        let cert_bad = CertificateDer::from(vec![9u8, 9, 9]);
        assert!(verifier
            .verify_server_cert(&cert_bad, &[], &host_a, &[], jumped_time)
            .is_err());
        assert!(verifier
            .verify_server_cert(&cert_bad, &[], &host_a, &[], jumped_time)
            .is_err());
        assert_eq!(inner.cert_calls.load(Ordering::SeqCst), 7);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn resilient_verifier_expires_ttl_and_runs_under_block_in_place() {
        let inner = Arc::new(CountingVerifier::new(true));
        let verifier =
            ResilientCertVerifier::new(inner.clone(), Duration::from_millis(35), true);
        let cert = CertificateDer::from(vec![7u8, 8, 9]);
        let host = ServerName::try_from("api.example.com").unwrap();
        let now = UnixTime::now();

        verifier
            .verify_server_cert(&cert, &[], &host, &[], now)
            .unwrap();
        assert_eq!(inner.cert_calls.load(Ordering::SeqCst), 1);

        tokio::time::sleep(Duration::from_millis(50)).await;
        verifier
            .verify_server_cert(&cert, &[], &host, &[], now)
            .unwrap();
        assert_eq!(inner.cert_calls.load(Ordering::SeqCst), 2);

        assert_eq!(
            verifier.supported_verify_schemes(),
            vec![SignatureScheme::ECDSA_NISTP256_SHA256]
        );
    }
}
