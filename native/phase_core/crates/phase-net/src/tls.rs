use std::sync::{Arc, OnceLock, RwLock};

use rustls::ClientConfig;
use rustls::RootCertStore;

static TLS_CONFIG: OnceLock<RwLock<Arc<ClientConfig>>> = OnceLock::new();
static CRYPTO_PROVIDER_INIT: OnceLock<()> = OnceLock::new();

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
fn build_platform_config() -> Option<Arc<ClientConfig>> {
    use rustls_platform_verifier::BuilderVerifierExt;
    ensure_crypto_provider();
    let builder = ClientConfig::builder();
    let mut cfg = builder.with_platform_verifier().ok()?.with_no_client_auth();
    cfg.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
    Some(Arc::new(cfg))
}

#[cfg(not(target_os = "android"))]
fn build_platform_config() -> Option<Arc<ClientConfig>> {
    None
}

/// Returns the shared process-wide rustls `ClientConfig` (ALPN h2 + http/1.1).
///
/// On Android, after `refresh_platform_tls()` is invoked from `PhaseApplication.onCreate()`
/// JNI initialization, this automatically uses `rustls-platform-verifier` (supporting enterprise
/// user CAs and Android TrustManager). Elsewhere, it uses bundled `webpki-roots`.
pub fn shared_tls_config() -> Arc<ClientConfig> {
    let lock = TLS_CONFIG.get_or_init(|| {
        let initial = build_platform_config().unwrap_or_else(build_webpki_config);
        RwLock::new(initial)
    });
    lock.read().unwrap().clone()
}

/// Rebuilds the process-wide TLS configuration after Android `rustls_platform_verifier::android::init_with_env`
/// has been initialized from JNI.
pub fn refresh_platform_tls() {
    if let Some(cfg) = build_platform_config() {
        let lock = TLS_CONFIG.get_or_init(|| RwLock::new(cfg.clone()));
        if let Ok(mut guard) = lock.write() {
            *guard = cfg;
        }
    }
}
