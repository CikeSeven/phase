//! Android platform TLS certificate verifier over JNI.
//!
//! Bridges rustls `ServerCertVerifier` to `app.xiangyue.phase.nativecore.AndroidCertificateVerifier`:
//! - Uses Android's `AndroidCAStore` + `X509TrustManagerExtensions` (system CAs including APEX
//!   updates plus user/enterprise CAs) without synchronous online HTTP CRL downloads.
//! - Validates stapled OCSP responses offline when present and rejects only on explicit `REVOKED`.
//! - Performs strict RFC 6125 hostname/IP matching and TLS 1.2/1.3 handshake signature checks in Rust.

use rustls::{CertificateError, Error as TlsError};

#[cfg(target_os = "android")]
use std::sync::{Arc, OnceLock};

#[cfg(target_os = "android")]
use jni::objects::{Global, JByteArray, JClass, JObject, JObjectArray, JString, JValue};
#[cfg(target_os = "android")]
use jni::signature::MethodSignature;
#[cfg(target_os = "android")]
use jni::{jni_sig, jni_str, Env, JavaVM};
#[cfg(target_os = "android")]
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
#[cfg(target_os = "android")]
use rustls::crypto::{verify_tls12_signature, verify_tls13_signature, CryptoProvider};
#[cfg(target_os = "android")]
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
#[cfg(target_os = "android")]
use rustls::{DigitallySignedStruct, SignatureScheme};

// Must stay in lockstep with `AndroidCertificateVerifier.kt`.
pub(crate) const STATUS_OK: i32 = 0;
pub(crate) const STATUS_UNAVAILABLE: i32 = 1;
pub(crate) const STATUS_EXPIRED: i32 = 2;
pub(crate) const STATUS_NOT_VALID_YET: i32 = 3;
pub(crate) const STATUS_UNKNOWN_CERT: i32 = 4;
pub(crate) const STATUS_REVOKED: i32 = 5;
pub(crate) const STATUS_INVALID_ENCODING: i32 = 6;
pub(crate) const STATUS_INVALID_EXTENSION: i32 = 7;

/// Maps the numeric status returned by `AndroidCertificateVerifier.verifyCertificateChain`
/// into a typed rustls [TlsError]. Returns `Ok(())` for `STATUS_OK` so the caller proceeds
/// to Rust-side hostname verification.
pub(crate) fn map_status_code(code: i32, message: Option<&str>) -> Result<(), TlsError> {
    match code {
        STATUS_OK => Ok(()),
        STATUS_UNAVAILABLE => Err(TlsError::General(
            "No system trust stores available".to_string(),
        )),
        STATUS_EXPIRED => Err(TlsError::InvalidCertificate(CertificateError::Expired)),
        STATUS_NOT_VALID_YET => Err(TlsError::InvalidCertificate(CertificateError::NotValidYet)),
        STATUS_UNKNOWN_CERT => Err(TlsError::InvalidCertificate(CertificateError::UnknownIssuer)),
        STATUS_REVOKED => Err(TlsError::InvalidCertificate(CertificateError::Revoked)),
        STATUS_INVALID_ENCODING => Err(TlsError::InvalidCertificate(CertificateError::BadEncoding)),
        STATUS_INVALID_EXTENSION => {
            Err(TlsError::InvalidCertificate(CertificateError::InvalidPurpose))
        }
        other => Err(TlsError::General(match message {
            Some(detail) if !detail.is_empty() => {
                format!("unexpected Android verifier status {other}: {detail}")
            }
            _ => format!("unexpected Android verifier status {other}"),
        })),
    }
}

#[cfg(target_os = "android")]
const AUTH_TYPE: &str = "RSA";

#[cfg(target_os = "android")]
struct AndroidJniState {
    vm: JavaVM,
    verifier_class: Global<JClass<'static>>,
}

#[cfg(target_os = "android")]
static ANDROID_JNI: OnceLock<AndroidJniState> = OnceLock::new();

/// Captures the Android `JavaVM` and a global reference to `AndroidCertificateVerifier`
/// while running on the application's Java thread (where the app `ClassLoader` is active).
#[cfg(target_os = "android")]
pub fn init_android_tls(env: &mut Env<'_>) -> Result<(), jni::errors::Error> {
    if ANDROID_JNI.get().is_some() {
        return Ok(());
    }
    let vm = env.get_java_vm()?;
    let cls = env.find_class(jni_str!(
        "app/xiangyue/phase/nativecore/AndroidCertificateVerifier"
    ))?;
    let global_cls = env.new_global_ref(cls)?;
    let _ = ANDROID_JNI.set(AndroidJniState {
        vm,
        verifier_class: global_cls,
    });
    Ok(())
}

#[cfg(target_os = "android")]
#[derive(Debug)]
pub(crate) struct AndroidPlatformVerifier {
    crypto_provider: Arc<CryptoProvider>,
}

#[cfg(target_os = "android")]
impl AndroidPlatformVerifier {
    pub(crate) fn new(crypto_provider: Arc<CryptoProvider>) -> Option<Self> {
        ANDROID_JNI.get()?;
        Some(Self { crypto_provider })
    }

    fn call_android_verifier(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp_response: &[u8],
        now: UnixTime,
    ) -> Result<(i32, Option<String>), TlsError> {
        let state = ANDROID_JNI
            .get()
            .ok_or_else(|| TlsError::General("Android TLS verifier not initialized".to_string()))?;

        let now_ms: i64 = now
            .as_secs()
            .checked_mul(1000)
            .and_then(|ms| i64::try_from(ms).ok())
            .ok_or(TlsError::FailedToGetCurrentTime)?;

        let raw_host = server_name.to_str();
        let trimmed_host = raw_host.strip_suffix('.').unwrap_or(&raw_host);

        state
            .vm
            .attach_current_thread_for_scope(|env| -> Result<(i32, Option<String>), jni::errors::Error> {
                let cert_list = JObjectArray::<JByteArray>::new(
                    env,
                    intermediates.len() + 1,
                    &JByteArray::null(),
                )?;
                let leaf_arr = env.byte_array_from_slice(end_entity.as_ref())?;
                cert_list.set_element(env, 0, leaf_arr)?;
                for (idx, cert) in intermediates.iter().enumerate() {
                    let cert_arr = env.byte_array_from_slice(cert.as_ref())?;
                    cert_list.set_element(env, idx + 1, cert_arr)?;
                }

                let j_ocsp = if ocsp_response.is_empty() {
                    JByteArray::null()
                } else {
                    env.byte_array_from_slice(ocsp_response)?
                };
                let j_host = env.new_string(trimmed_host)?;
                let j_auth_type = env.new_string(AUTH_TYPE)?;

                const VERIFY_SIG: MethodSignature<'static, 'static> = jni_sig!(
                    (
                        JString,
                        JString,
                        byte[],
                        jlong,
                        byte[][]
                    ) -> app.xiangyue.phase.nativecore.AndroidCertVerificationResult
                );

                let result = env
                    .call_static_method(
                        &*state.verifier_class,
                        jni_str!("verifyCertificateChain"),
                        VERIFY_SIG,
                        &[
                            JValue::from(&j_host),
                            JValue::from(&j_auth_type),
                            JValue::from(&j_ocsp),
                            JValue::Long(now_ms),
                            JValue::from(&JObject::from(cert_list)),
                        ],
                    )?
                    .l()?;

                if result.is_null() {
                    return Ok((
                        STATUS_UNAVAILABLE,
                        Some("AndroidCertificateVerifier returned null".to_string()),
                    ));
                }

                let code = env
                    .get_field(&result, jni_str!("code"), jni_sig!(jint))?
                    .i()?;
                let msg_obj = env
                    .get_field(&result, jni_str!("message"), jni_sig!(java.lang.String))?
                    .l()?;
                let msg = if msg_obj.is_null() {
                    None
                } else {
                    env.cast_local::<JString>(msg_obj)
                        .and_then(|s| s.try_to_string(env))
                        .ok()
                };
                Ok((code, msg))
            })
            .map_err(|e| {
                TlsError::General(format!("failed to call Android certificate verifier: {e:?}"))
            })
    }
}

#[cfg(target_os = "android")]
impl ServerCertVerifier for AndroidPlatformVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp_response: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, TlsError> {
        let (code, msg) =
            self.call_android_verifier(end_entity, intermediates, server_name, ocsp_response, now)?;
        map_status_code(code, msg.as_deref())?;
        // Enforce strict RFC 6125 DNS/IP SAN matching in Rust after platform trust passes.
        rustls::client::verify_server_name(
            &rustls::server::ParsedCertificate::try_from(end_entity)?,
            server_name,
        )?;
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        verify_tls12_signature(
            message,
            cert,
            dss,
            &self.crypto_provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        verify_tls13_signature(
            message,
            cert,
            dss,
            &self.crypto_provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.crypto_provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_every_android_status_code_accurately() {
        assert!(map_status_code(STATUS_OK, None).is_ok());
        assert!(matches!(
            map_status_code(STATUS_UNAVAILABLE, None),
            Err(TlsError::General(ref s)) if s.contains("No system trust stores available")
        ));
        assert!(matches!(
            map_status_code(STATUS_EXPIRED, Some("expired")),
            Err(TlsError::InvalidCertificate(CertificateError::Expired))
        ));
        assert!(matches!(
            map_status_code(STATUS_NOT_VALID_YET, Some("not yet valid")),
            Err(TlsError::InvalidCertificate(CertificateError::NotValidYet))
        ));
        assert!(matches!(
            map_status_code(STATUS_UNKNOWN_CERT, Some("untrusted")),
            Err(TlsError::InvalidCertificate(CertificateError::UnknownIssuer))
        ));
        assert!(matches!(
            map_status_code(STATUS_REVOKED, Some("revoked")),
            Err(TlsError::InvalidCertificate(CertificateError::Revoked))
        ));
        assert!(matches!(
            map_status_code(STATUS_INVALID_ENCODING, None),
            Err(TlsError::InvalidCertificate(CertificateError::BadEncoding))
        ));
        assert!(matches!(
            map_status_code(STATUS_INVALID_EXTENSION, None),
            Err(TlsError::InvalidCertificate(CertificateError::InvalidPurpose))
        ));
        assert!(matches!(
            map_status_code(99, Some("boom")),
            Err(TlsError::General(ref s)) if s.contains("99") && s.contains("boom")
        ));
    }
}
