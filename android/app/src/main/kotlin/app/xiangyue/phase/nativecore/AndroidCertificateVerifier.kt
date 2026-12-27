package app.xiangyue.phase.nativecore

import android.net.http.X509TrustManagerExtensions
import android.util.Log
import java.io.ByteArrayInputStream
import java.security.KeyStore
import java.security.KeyStoreException
import java.security.cert.CertPathValidator
import java.security.cert.CertPathValidatorException
import java.security.cert.CertificateException
import java.security.cert.CertificateExpiredException
import java.security.cert.CertificateFactory
import java.security.cert.CertificateNotYetValidException
import java.security.cert.CertificateParsingException
import java.security.cert.PKIXParameters
import java.security.cert.PKIXRevocationChecker
import java.security.cert.TrustAnchor
import java.security.cert.X509Certificate
import java.util.Date
import java.util.EnumSet
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/**
 * Result returned across JNI to Rust `phase-net`'s `AndroidPlatformVerifier`.
 *
 * Field names and types (`code: Int`, `message: String?`) are part of the JNI contract
 * and kept via `proguard-rules.pro`.
 */
class AndroidCertVerificationResult(
    @JvmField val code: Int,
    @JvmField val message: String? = null,
)

/**
 * Android TLS server certificate verifier invoked from Rust `phase-net` over JNI.
 *
 * Responsibilities:
 * - Inputs: DER-encoded peer certificate chain (`[leaf, intermediates...]`), server hostname/IP,
 *   TLS auth type, optional stapled OCSP response bytes, and validation timestamp (`nowMs`).
 * - Outputs: [AndroidCertVerificationResult] carrying a numeric status code and optional
 *   non-sensitive diagnostic message (Rust performs strict RFC 6125 hostname/IP matching on `OK`).
 * - Side effects: Lazily initializes Android's `AndroidCAStore` [X509TrustManagerExtensions]
 *   (trusting system CAs including Android 14+ APEX Conscrypt updates plus user/enterprise CAs)
 *   and logs non-sensitive verification warnings via [Log.w].
 *
 * Why this does NOT perform synchronous online HTTP CRL downloads:
 * Android's OpenJDK `sun.security.provider.certpath.RevocationChecker` (default `PREFER_OCSP`)
 * throws `BasicReason.UNSPECIFIED` (non-soft-fail) when a certificate omits an OCSP responder URL
 * (e.g. modern Let's Encrypt CRL-only certificates). On fallback CRL timeout/error, `check()`
 * requires BOTH primary and fallback errors to be soft-fail and re-throws the OCSP exception even
 * under `Option.SOFT_FAIL`, which upstream `rustls-platform-verifier` misclassifies as `Revoked`.
 * Matching Android Conscrypt / OkHttp / Chromium behavior on mobile, we verify chains against
 * `X509TrustManagerExtensions` without blocking network CRL fetches, and validate stapled OCSP
 * responses strictly offline (`NO_FALLBACK`, `ONLY_END_ENTITY`, `SOFT_FAIL`), rejecting only on
 * explicit `BasicReason.REVOKED`.
 */
object AndroidCertificateVerifier {
    private const val TAG = "PhaseAndroidCertVerifier"

    // Must stay in lockstep with `native/phase_core/crates/phase-net/src/android_tls.rs`.
    const val STATUS_OK = 0
    const val STATUS_UNAVAILABLE = 1
    const val STATUS_EXPIRED = 2
    const val STATUS_NOT_VALID_YET = 3
    const val STATUS_UNKNOWN_CERT = 4
    const val STATUS_REVOKED = 5
    const val STATUS_INVALID_ENCODING = 6
    const val STATUS_INVALID_EXTENSION = 7

    private const val OID_SERVER_AUTH = "1.3.6.1.5.5.7.3.1"
    private const val OID_ANY_EKU = "2.5.29.37.0"
    private val ALLOWED_EKU_OIDS = setOf(OID_SERVER_AUTH, OID_ANY_EKU)

    private val systemTrustManager: X509TrustManagerExtensions? by lazy {
        buildAndroidTrustManager()
    }

    @JvmStatic
    fun verifyCertificateChain(
        serverName: String,
        authType: String,
        ocspResponse: ByteArray?,
        nowMs: Long,
        certChainDer: Array<ByteArray>,
    ): AndroidCertVerificationResult {
        val tm = systemTrustManager ?: return AndroidCertVerificationResult(
            STATUS_UNAVAILABLE,
            "No Android X509TrustManager available",
        )
        return verifyWithTrustChecker(
            serverName = serverName,
            authType = authType,
            ocspResponse = ocspResponse,
            nowMs = nowMs,
            certChainDer = certChainDer,
            checkServerTrusted = { chain, type, host ->
                tm.checkServerTrusted(chain, type, host)
            },
        )
    }

    internal fun verifyWithTrustChecker(
        serverName: String,
        authType: String,
        ocspResponse: ByteArray?,
        nowMs: Long,
        certChainDer: Array<ByteArray>,
        checkServerTrusted: (Array<X509Certificate>, String, String) -> List<X509Certificate>,
    ): AndroidCertVerificationResult {
        if (certChainDer.isEmpty()) {
            return AndroidCertVerificationResult(STATUS_INVALID_ENCODING, "Empty certificate chain")
        }

        val certFactory = try {
            CertificateFactory.getInstance("X.509")
        } catch (e: Exception) {
            return AndroidCertVerificationResult(
                STATUS_UNAVAILABLE,
                "X.509 CertificateFactory unavailable: ${e.javaClass.simpleName}",
            )
        }

        val certs = try {
            certChainDer.map { der ->
                certFactory.generateCertificate(ByteArrayInputStream(der)) as X509Certificate
            }
        } catch (e: Exception) {
            return AndroidCertVerificationResult(
                STATUS_INVALID_ENCODING,
                "${e.javaClass.simpleName}: ${e.message}",
            )
        }

        val leaf = certs[0]
        val checkDate = Date(nowMs)
        try {
            leaf.checkValidity(checkDate)
        } catch (e: CertificateExpiredException) {
            return AndroidCertVerificationResult(STATUS_EXPIRED, e.message)
        } catch (e: CertificateNotYetValidException) {
            return AndroidCertVerificationResult(STATUS_NOT_VALID_YET, e.message)
        }

        if (!hasAllowedServerEku(leaf)) {
            return AndroidCertVerificationResult(
                STATUS_INVALID_EXTENSION,
                "Leaf certificate EKU does not permit TLS server authentication",
            )
        }

        val verifiedChain = try {
            checkServerTrusted(certs.toTypedArray(), authType, serverName)
        } catch (e: CertificateException) {
            val status = classifyTrustException(e)
            logWarn("Certificate trust check failed (status=$status): ${e.javaClass.simpleName}: ${e.message}")
            return AndroidCertVerificationResult(status, "${e.javaClass.simpleName}: ${e.message}")
        }

        // Only verify revocation offline when the server provided a stapled OCSP response.
        if (ocspResponse != null && ocspResponse.isNotEmpty() && verifiedChain.size >= 2) {
            val ocspFailure = verifyStapledOcspOffline(
                certFactory = certFactory,
                verifiedChain = verifiedChain,
                ocspResponse = ocspResponse,
                checkDate = checkDate,
            )
            if (ocspFailure != null) {
                logWarn("Stapled OCSP rejected certificate: ${ocspFailure.message}")
                return ocspFailure
            }
        }

        return AndroidCertVerificationResult(STATUS_OK, null)
    }

    private fun hasAllowedServerEku(leaf: X509Certificate): Boolean {
        return try {
            val ekus = leaf.extendedKeyUsage
            ekus == null || ekus.any { it in ALLOWED_EKU_OIDS }
        } catch (_: CertificateParsingException) {
            false
        } catch (_: NullPointerException) {
            false
        }
    }

    private fun classifyTrustException(error: CertificateException): Int {
        var current: Throwable? = error
        var depth = 0
        while (current != null && depth < 12) {
            when (current) {
                is CertificateExpiredException -> return STATUS_EXPIRED
                is CertificateNotYetValidException -> return STATUS_NOT_VALID_YET
                is CertPathValidatorException -> {
                    if (current.reason == CertPathValidatorException.BasicReason.REVOKED) {
                        return STATUS_REVOKED
                    }
                }
            }
            current = current.cause
            depth++
        }
        return STATUS_UNKNOWN_CERT
    }

    private fun verifyStapledOcspOffline(
        certFactory: CertificateFactory,
        verifiedChain: List<X509Certificate>,
        ocspResponse: ByteArray,
        checkDate: Date,
    ): AndroidCertVerificationResult? {
        return try {
            val pathCerts = verifiedChain.dropLast(1)
            if (pathCerts.isEmpty()) return null
            val rootAnchor = TrustAnchor(verifiedChain.last(), null)

            val validator = CertPathValidator.getInstance("PKIX")
            val revChecker = validator.revocationChecker as? PKIXRevocationChecker ?: return null
            revChecker.options = EnumSet.of(
                PKIXRevocationChecker.Option.ONLY_END_ENTITY,
                PKIXRevocationChecker.Option.NO_FALLBACK,
                PKIXRevocationChecker.Option.SOFT_FAIL,
            )
            // Bind the staple to the exact leaf object inside `pathCerts` so `RevocationChecker`
            // consumes the stapled bytes offline and never attempts an online OCSP/CRL request.
            revChecker.ocspResponses = mapOf(pathCerts[0] to ocspResponse)

            val params = PKIXParameters(setOf(rootAnchor)).apply {
                isRevocationEnabled = false
                date = checkDate
                certPathCheckers = listOf(revChecker)
            }
            validator.validate(certFactory.generateCertPath(pathCerts), params)
            null
        } catch (e: CertPathValidatorException) {
            if (e.reason == CertPathValidatorException.BasicReason.REVOKED) {
                AndroidCertVerificationResult(STATUS_REVOKED, e.message ?: e.toString())
            } else {
                logWarn("Ignoring non-revoked stapled OCSP error (${e.reason}): ${e.javaClass.simpleName}")
                null
            }
        } catch (e: Exception) {
            logWarn("Ignoring stapled OCSP verification error: ${e.javaClass.simpleName}")
            null
        }
    }

    private fun buildAndroidTrustManager(): X509TrustManagerExtensions? {
        return try {
            val keyStore = try {
                KeyStore.getInstance("AndroidCAStore").apply { load(null) }
            } catch (_: KeyStoreException) {
                null
            }
            val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
            tmf.init(keyStore)
            val x509Tm = tmf.trustManagers.firstOrNull { it is X509TrustManager } as? X509TrustManager
            if (x509Tm == null) {
                logWarn("No X509TrustManager found in default TrustManagerFactory")
                null
            } else {
                X509TrustManagerExtensions(x509Tm)
            }
        } catch (e: Exception) {
            logWarn("Failed to initialize Android X509TrustManagerExtensions: ${e.javaClass.simpleName}")
            null
        }
    }

    private fun logWarn(msg: String) {
        runCatching { Log.w(TAG, msg) }
    }
}
