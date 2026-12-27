package app.xiangyue.phase.nativecore

import java.io.ByteArrayOutputStream
import java.io.File
import java.lang.reflect.Modifier
import java.math.BigInteger
import java.net.ServerSocket
import java.nio.charset.StandardCharsets
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.Signature
import java.security.cert.CertPathValidatorException
import java.security.cert.CertificateException
import java.security.cert.CertificateExpiredException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicInteger
import javax.xml.XMLConstants
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * Verifies the JNI contract, ProGuard rules, minimal NetworkSecurityConfig, and real X.509 /
 * offline stapled OCSP verification behavior of [AndroidCertificateVerifier].
 */
class AndroidCertificateVerifierTest {
    @Test
    fun jniContractAndStatusCodesStayInLockstepWithRust() {
        val verifierClass = AndroidCertificateVerifier::class.java
        val resultClass = AndroidCertVerificationResult::class.java

        val verifyMethod = verifierClass.getDeclaredMethod(
            "verifyCertificateChain",
            String::class.java,
            String::class.java,
            ByteArray::class.java,
            java.lang.Long.TYPE,
            Array<ByteArray>::class.java,
        )
        assertNotNull(verifyMethod)
        assertTrue(Modifier.isStatic(verifyMethod.modifiers))
        assertEquals(resultClass, verifyMethod.returnType)

        val codeField = resultClass.getDeclaredField("code")
        assertEquals(Integer.TYPE, codeField.type)
        assertTrue(Modifier.isPublic(codeField.modifiers))

        val messageField = resultClass.getDeclaredField("message")
        assertEquals(String::class.java, messageField.type)
        assertTrue(Modifier.isPublic(messageField.modifiers))

        val rustFile = File("../../native/phase_core/crates/phase-net/src/android_tls.rs")
        assertTrue("android_tls.rs must exist", rustFile.isFile)
        val rustText = rustFile.readText()
        val expectedConstants = mapOf(
            "STATUS_OK" to AndroidCertificateVerifier.STATUS_OK,
            "STATUS_UNAVAILABLE" to AndroidCertificateVerifier.STATUS_UNAVAILABLE,
            "STATUS_EXPIRED" to AndroidCertificateVerifier.STATUS_EXPIRED,
            "STATUS_NOT_VALID_YET" to AndroidCertificateVerifier.STATUS_NOT_VALID_YET,
            "STATUS_UNKNOWN_CERT" to AndroidCertificateVerifier.STATUS_UNKNOWN_CERT,
            "STATUS_REVOKED" to AndroidCertificateVerifier.STATUS_REVOKED,
            "STATUS_INVALID_ENCODING" to AndroidCertificateVerifier.STATUS_INVALID_ENCODING,
            "STATUS_INVALID_EXTENSION" to AndroidCertificateVerifier.STATUS_INVALID_EXTENSION,
        )
        for ((name, value) in expectedConstants) {
            assertTrue(
                "android_tls.rs must match $name = $value",
                rustText.contains("pub(crate) const $name: i32 = $value;"),
            )
        }

        val proguard = File("proguard-rules.pro").readText()
        assertTrue(proguard.contains("app.xiangyue.phase.nativecore.AndroidCertificateVerifier"))
        assertTrue(proguard.contains("app.xiangyue.phase.nativecore.AndroidCertVerificationResult"))
    }

    @Test
    fun networkSecurityConfigRestrictsCleartextToLoopbackOnly() {
        val configFile = File("src/main/res/xml/network_security_config.xml")
        assertTrue("Static network_security_config.xml must exist", configFile.isFile)
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = false
            setFeature(XMLConstants.FEATURE_SECURE_PROCESSING, true)
            setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
        }
        val root = factory.newDocumentBuilder().parse(configFile).documentElement
        assertEquals("network-security-config", root.tagName)

        val baseConfigs = directChildren(root, "base-config")
        assertEquals(1, baseConfigs.size)
        assertEquals("false", baseConfigs.single().getAttribute("cleartextTrafficPermitted"))

        val allowedHosts = linkedMapOf<String, String>()
        for (dc in directChildren(root, "domain-config")) {
            assertEquals("true", dc.getAttribute("cleartextTrafficPermitted"))
            val domains = dc.getElementsByTagName("domain")
            for (i in 0 until domains.length) {
                val el = domains.item(i) as Element
                val host = el.textContent.trim().lowercase(Locale.ROOT)
                assertFalse("Duplicate domain: $host", allowedHosts.containsKey(host))
                allowedHosts[host] = el.getAttribute("includeSubdomains")
            }
        }
        assertEquals(mapOf("127.0.0.1" to "false", "localhost" to "false"), allowedHosts)
    }

    @Test
    fun crlOnlyCertWithUnreachableCrlDpSucceedsWithoutNetworkFetch() {
        val acceptedConnections = AtomicInteger(0)
        val server = ServerSocket(0)
        val acceptThread = Thread {
            while (!server.isClosed) {
                try {
                    val s = server.accept()
                    acceptedConnections.incrementAndGet()
                    s.close()
                } catch (_: Exception) {
                    break
                }
            }
        }.apply {
            isDaemon = true
            start()
        }

        try {
            val nowMs = System.currentTimeMillis()
            val caKeys = generateEcKeyPair()
            val leafKeys = generateEcKeyPair()
            val caDer = buildSelfSignedCaCert(caKeys, "CN=Phase Test CA", nowMs - 86_400_000L, nowMs + 86_400_000L * 30)
            val leafDer = buildLeafCert(
                caKeys = caKeys,
                caSubjectCn = "CN=Phase Test CA",
                leafKeys = leafKeys,
                leafCn = "CN=api.example.test",
                serial = BigInteger.valueOf(1001L),
                notBeforeMs = nowMs - 3_600_000L,
                notAfterMs = nowMs + 86_400_000L * 10,
                ekuOids = listOf("1.3.6.1.5.5.7.3.1"),
                crlUrl = "http://127.0.0.1:${server.localPort}/31.crl",
            )
            val cf = CertificateFactory.getInstance("X.509")
            val caCert = cf.generateCertificate(caDer.inputStream()) as X509Certificate

            val result = AndroidCertificateVerifier.verifyWithTrustChecker(
                serverName = "api.example.test",
                authType = "RSA",
                ocspResponse = null,
                nowMs = nowMs,
                certChainDer = arrayOf(leafDer),
                checkServerTrusted = { chain, _, _ -> chain.toList() + caCert },
            )
            assertEquals("CRL-only cert must succeed without online CRL fetch", AndroidCertificateVerifier.STATUS_OK, result.code)
            assertEquals("Verifier must never open an online HTTP connection to CRL DP", 0, acceptedConnections.get())
        } finally {
            server.close()
            acceptThread.join(500)
        }
    }

    @Test
    fun rejectsBadEncodingExpiredNotYetValidBadEkuAndUntrustedChain() {
        val nowMs = System.currentTimeMillis()
        val caKeys = generateEcKeyPair()
        val leafKeys = generateEcKeyPair()
        val caDer = buildSelfSignedCaCert(caKeys, "CN=Phase Test CA", nowMs - 86_400_000L * 10, nowMs + 86_400_000L * 30)
        val cf = CertificateFactory.getInstance("X.509")
        val caCert = cf.generateCertificate(caDer.inputStream()) as X509Certificate

        // Empty chain
        assertEquals(
            AndroidCertificateVerifier.STATUS_INVALID_ENCODING,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, emptyArray(),
            ) { chain, _, _ -> chain.toList() }.code,
        )

        // Corrupt DER
        assertEquals(
            AndroidCertificateVerifier.STATUS_INVALID_ENCODING,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, arrayOf(byteArrayOf(1, 2, 3)),
            ) { chain, _, _ -> chain.toList() }.code,
        )

        // Expired leaf
        val expiredLeaf = buildLeafCert(
            caKeys, "CN=Phase Test CA", leafKeys, "CN=api.example.test",
            BigInteger.valueOf(2001L), nowMs - 7_200_000L, nowMs - 3_600_000L,
            listOf("1.3.6.1.5.5.7.3.1"), null,
        )
        assertEquals(
            AndroidCertificateVerifier.STATUS_EXPIRED,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, arrayOf(expiredLeaf),
            ) { chain, _, _ -> chain.toList() + caCert }.code,
        )

        // Not yet valid leaf
        val futureLeaf = buildLeafCert(
            caKeys, "CN=Phase Test CA", leafKeys, "CN=api.example.test",
            BigInteger.valueOf(2002L), nowMs + 3_600_000L, nowMs + 7_200_000L,
            listOf("1.3.6.1.5.5.7.3.1"), null,
        )
        assertEquals(
            AndroidCertificateVerifier.STATUS_NOT_VALID_YET,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, arrayOf(futureLeaf),
            ) { chain, _, _ -> chain.toList() + caCert }.code,
        )

        // Wrong EKU (clientAuth only)
        val clientAuthLeaf = buildLeafCert(
            caKeys, "CN=Phase Test CA", leafKeys, "CN=api.example.test",
            BigInteger.valueOf(2003L), nowMs - 3_600_000L, nowMs + 86_400_000L,
            listOf("1.3.6.1.5.5.7.3.2"), null,
        )
        assertEquals(
            AndroidCertificateVerifier.STATUS_INVALID_EXTENSION,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, arrayOf(clientAuthLeaf),
            ) { chain, _, _ -> chain.toList() + caCert }.code,
        )

        // anyExtendedKeyUsage & absent EKU are both accepted
        val anyEkuLeaf = buildLeafCert(
            caKeys, "CN=Phase Test CA", leafKeys, "CN=api.example.test",
            BigInteger.valueOf(2004L), nowMs - 3_600_000L, nowMs + 86_400_000L,
            listOf("2.5.29.37.0"), null,
        )
        assertEquals(
            AndroidCertificateVerifier.STATUS_OK,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, arrayOf(anyEkuLeaf),
            ) { chain, _, _ -> chain.toList() + caCert }.code,
        )
        val noEkuLeaf = buildLeafCert(
            caKeys, "CN=Phase Test CA", leafKeys, "CN=api.example.test",
            BigInteger.valueOf(2005L), nowMs - 3_600_000L, nowMs + 86_400_000L,
            null, null,
        )
        assertEquals(
            AndroidCertificateVerifier.STATUS_OK,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, arrayOf(noEkuLeaf),
            ) { chain, _, _ -> chain.toList() + caCert }.code,
        )

        // Untrusted chain -> STATUS_UNKNOWN_CERT
        assertEquals(
            AndroidCertificateVerifier.STATUS_UNKNOWN_CERT,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, arrayOf(noEkuLeaf),
            ) { _, _, _ -> throw CertificateException("Chain validation failed") }.code,
        )

        // Wrapped expired intermediate -> STATUS_EXPIRED
        assertEquals(
            AndroidCertificateVerifier.STATUS_EXPIRED,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, arrayOf(noEkuLeaf),
            ) { _, _, _ -> throw CertificateException("Intermediate expired", CertificateExpiredException("expired")) }.code,
        )

        // Wrapped explicit REVOKED -> STATUS_REVOKED
        assertEquals(
            AndroidCertificateVerifier.STATUS_REVOKED,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                "api.example.test", "RSA", null, nowMs, arrayOf(noEkuLeaf),
            ) { _, _, _ ->
                throw CertificateException(
                    "Blocklisted",
                    CertPathValidatorException(
                        "Certificate revoked",
                        null,
                        null,
                        -1,
                        CertPathValidatorException.BasicReason.REVOKED,
                    ),
                )
            }.code,
        )
    }

    @Test
    fun offlineStapledOcspAcceptsGoodRejectsRevokedAndSoftFailsMalformed() {
        val nowMs = System.currentTimeMillis()
        val caKeys = generateEcKeyPair()
        val leafKeys = generateEcKeyPair()
        val serial = BigInteger.valueOf(3001L)
        val caDer = buildSelfSignedCaCert(caKeys, "CN=Phase Test CA", nowMs - 86_400_000L, nowMs + 86_400_000L * 30)
        val leafDer = buildLeafCert(
            caKeys = caKeys,
            caSubjectCn = "CN=Phase Test CA",
            leafKeys = leafKeys,
            leafCn = "CN=api.example.test",
            serial = serial,
            notBeforeMs = nowMs - 3_600_000L,
            notAfterMs = nowMs + 86_400_000L * 10,
            ekuOids = listOf("1.3.6.1.5.5.7.3.1"),
            crlUrl = "http://127.0.0.1:1/unreachable.crl",
        )
        val cf = CertificateFactory.getInstance("X.509")
        val caCert = cf.generateCertificate(caDer.inputStream()) as X509Certificate

        val goodOcsp = buildSignedOcspResponse(
            signingKey = caKeys.private,
            caCert = caCert,
            leafSerial = serial,
            revokedAtMs = null,
            nowMs = nowMs,
        )
        val goodResult = AndroidCertificateVerifier.verifyWithTrustChecker(
            serverName = "api.example.test",
            authType = "RSA",
            ocspResponse = goodOcsp,
            nowMs = nowMs,
            certChainDer = arrayOf(leafDer),
            checkServerTrusted = { chain, _, _ -> chain.toList() + caCert },
        )
        assertEquals(AndroidCertificateVerifier.STATUS_OK, goodResult.code)

        val revokedOcsp = buildSignedOcspResponse(
            signingKey = caKeys.private,
            caCert = caCert,
            leafSerial = serial,
            revokedAtMs = nowMs - 60_000L,
            nowMs = nowMs,
        )
        val revokedResult = AndroidCertificateVerifier.verifyWithTrustChecker(
            serverName = "api.example.test",
            authType = "RSA",
            ocspResponse = revokedOcsp,
            nowMs = nowMs,
            certChainDer = arrayOf(leafDer),
            checkServerTrusted = { chain, _, _ -> chain.toList() + caCert },
        )
        assertEquals(AndroidCertificateVerifier.STATUS_REVOKED, revokedResult.code)

        // Malformed OCSP staple must NOT falsely report STATUS_REVOKED.
        val malformedResult = AndroidCertificateVerifier.verifyWithTrustChecker(
            serverName = "api.example.test",
            authType = "RSA",
            ocspResponse = byteArrayOf(0x30, 0x03, 0x01, 0x01, 0x00),
            nowMs = nowMs,
            certChainDer = arrayOf(leafDer),
            checkServerTrusted = { chain, _, _ -> chain.toList() + caCert },
        )
        assertEquals(AndroidCertificateVerifier.STATUS_OK, malformedResult.code)

        // Revoked OCSP staple signed by an attacker key (not CA) must be ignored, not trusted as REVOKED.
        val attackerKeys = generateEcKeyPair()
        val forgedRevokedOcsp = buildSignedOcspResponse(
            signingKey = attackerKeys.private,
            caCert = caCert,
            leafSerial = serial,
            revokedAtMs = nowMs - 60_000L,
            nowMs = nowMs,
        )
        val forgedResult = AndroidCertificateVerifier.verifyWithTrustChecker(
            serverName = "api.example.test",
            authType = "RSA",
            ocspResponse = forgedRevokedOcsp,
            nowMs = nowMs,
            certChainDer = arrayOf(leafDer),
            checkServerTrusted = { chain, _, _ -> chain.toList() + caCert },
        )
        assertEquals(AndroidCertificateVerifier.STATUS_OK, forgedResult.code)

        // 3-cert chain [leaf, intermediate, root] with stapled OCSP signed by the intermediate CA.
        val interKeys = generateEcKeyPair()
        val interDer = buildIntermediateCaCert(
            rootKeys = caKeys,
            rootCn = "CN=Phase Test CA",
            interKeys = interKeys,
            interCn = "CN=Phase Test Intermediate",
            serial = BigInteger.valueOf(3100L),
            notBeforeMs = nowMs - 86_400_000L,
            notAfterMs = nowMs + 86_400_000L * 20,
        )
        val interCert = cf.generateCertificate(interDer.inputStream()) as X509Certificate
        val leaf3Serial = BigInteger.valueOf(3101L)
        val leaf3Der = buildLeafCert(
            caKeys = interKeys,
            caSubjectCn = "CN=Phase Test Intermediate",
            leafKeys = leafKeys,
            leafCn = "CN=chain3.example.test",
            serial = leaf3Serial,
            notBeforeMs = nowMs - 3_600_000L,
            notAfterMs = nowMs + 86_400_000L * 10,
            ekuOids = listOf("1.3.6.1.5.5.7.3.1"),
            crlUrl = "http://127.0.0.1:1/unreachable.crl",
        )
        val interGoodOcsp = buildSignedOcspResponse(
            signingKey = interKeys.private,
            caCert = interCert,
            leafSerial = leaf3Serial,
            revokedAtMs = null,
            nowMs = nowMs,
        )
        assertEquals(
            AndroidCertificateVerifier.STATUS_OK,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                serverName = "chain3.example.test",
                authType = "RSA",
                ocspResponse = interGoodOcsp,
                nowMs = nowMs,
                certChainDer = arrayOf(leaf3Der, interDer),
                checkServerTrusted = { chain, _, _ -> chain.toList() + caCert },
            ).code,
        )
        val interRevokedOcsp = buildSignedOcspResponse(
            signingKey = interKeys.private,
            caCert = interCert,
            leafSerial = leaf3Serial,
            revokedAtMs = nowMs - 60_000L,
            nowMs = nowMs,
        )
        assertEquals(
            AndroidCertificateVerifier.STATUS_REVOKED,
            AndroidCertificateVerifier.verifyWithTrustChecker(
                serverName = "chain3.example.test",
                authType = "RSA",
                ocspResponse = interRevokedOcsp,
                nowMs = nowMs,
                certChainDer = arrayOf(leaf3Der, interDer),
                checkServerTrusted = { chain, _, _ -> chain.toList() + caCert },
            ).code,
        )
    }

    // --- Minimal DER / X.509 v3 / RFC 6960 OCSP builders for self-contained unit tests ---

    private fun generateEcKeyPair(): KeyPair {
        val gen = KeyPairGenerator.getInstance("EC")
        gen.initialize(ECGenParameterSpec("secp256r1"))
        return gen.generateKeyPair()
    }

    private fun buildSelfSignedCaCert(
        caKeys: KeyPair,
        cn: String,
        notBeforeMs: Long,
        notAfterMs: Long,
    ): ByteArray {
        val subject = derNameCn(cn.removePrefix("CN="))
        val extensions = listOf(
            // BasicConstraints (2.5.29.19), critical=true, cA=TRUE
            derExtension("2.5.29.19", critical = true, value = derSeq(derBoolean(true))),
            // KeyUsage (2.5.29.15), critical=true, keyCertSign(5) | cRLSign(6) = 0x06, 1 unused bit -> 0x01 0x06
            derExtension("2.5.29.15", critical = true, value = derBitString(byteArrayOf(0x06), unusedBits = 1)),
        )
        return signX509V3(
            issuer = subject,
            subject = subject,
            subjectPublicKeyInfo = caKeys.public.encoded,
            serial = BigInteger.ONE,
            notBeforeMs = notBeforeMs,
            notAfterMs = notAfterMs,
            extensions = extensions,
            signingKey = caKeys.private,
        )
    }

    private fun buildIntermediateCaCert(
        rootKeys: KeyPair,
        rootCn: String,
        interKeys: KeyPair,
        interCn: String,
        serial: BigInteger,
        notBeforeMs: Long,
        notAfterMs: Long,
    ): ByteArray {
        val issuer = derNameCn(rootCn.removePrefix("CN="))
        val subject = derNameCn(interCn.removePrefix("CN="))
        val extensions = listOf(
            derExtension("2.5.29.19", critical = true, value = derSeq(derBoolean(true))),
            derExtension("2.5.29.15", critical = true, value = derBitString(byteArrayOf(0x06), unusedBits = 1)),
        )
        return signX509V3(
            issuer = issuer,
            subject = subject,
            subjectPublicKeyInfo = interKeys.public.encoded,
            serial = serial,
            notBeforeMs = notBeforeMs,
            notAfterMs = notAfterMs,
            extensions = extensions,
            signingKey = rootKeys.private,
        )
    }

    private fun buildLeafCert(
        caKeys: KeyPair,
        caSubjectCn: String,
        leafKeys: KeyPair,
        leafCn: String,
        serial: BigInteger,
        notBeforeMs: Long,
        notAfterMs: Long,
        ekuOids: List<String>?,
        crlUrl: String?,
    ): ByteArray {
        val issuer = derNameCn(caSubjectCn.removePrefix("CN="))
        val subject = derNameCn(leafCn.removePrefix("CN="))
        val extensions = mutableListOf<ByteArray>()
        if (ekuOids != null) {
            val ekuSeq = derSeq(*ekuOids.map(::derOid).toTypedArray())
            extensions.add(derExtension("2.5.29.37", critical = false, value = ekuSeq))
        }
        if (crlUrl != null) {
            // DistributionPoint ::= SEQUENCE { distributionPoint [0] EXPLICIT { fullName [0] IMPLICIT { uniformResourceIdentifier [6] IA5String } } }
            val uriGeneralName = derTagged(0x86, crlUrl.toByteArray(StandardCharsets.US_ASCII))
            val fullName = derTagged(0xA0, uriGeneralName)
            val dpName = derTagged(0xA0, fullName)
            val dp = derSeq(dpName)
            extensions.add(derExtension("2.5.29.31", critical = false, value = derSeq(dp)))
        }
        return signX509V3(
            issuer = issuer,
            subject = subject,
            subjectPublicKeyInfo = leafKeys.public.encoded,
            serial = serial,
            notBeforeMs = notBeforeMs,
            notAfterMs = notAfterMs,
            extensions = extensions,
            signingKey = caKeys.private,
        )
    }

    private fun signX509V3(
        issuer: ByteArray,
        subject: ByteArray,
        subjectPublicKeyInfo: ByteArray,
        serial: BigInteger,
        notBeforeMs: Long,
        notAfterMs: Long,
        extensions: List<ByteArray>,
        signingKey: java.security.PrivateKey,
    ): ByteArray {
        val sigAlg = derSeq(derOid("1.2.840.10045.4.3.2")) // ecdsa-with-SHA256
        val version = derTagged(0xA0, derInteger(BigInteger.valueOf(2))) // v3
        val validity = derSeq(derUtcTime(notBeforeMs), derUtcTime(notAfterMs))
        val tbsParts = mutableListOf(
            version,
            derInteger(serial),
            sigAlg,
            issuer,
            validity,
            subject,
            subjectPublicKeyInfo,
        )
        if (extensions.isNotEmpty()) {
            tbsParts.add(derTagged(0xA3, derSeq(*extensions.toTypedArray())))
        }
        val tbs = derSeq(*tbsParts.toTypedArray())
        val sigBytes = Signature.getInstance("SHA256withECDSA").run {
            initSign(signingKey)
            update(tbs)
            sign()
        }
        return derSeq(tbs, sigAlg, derBitString(sigBytes, unusedBits = 0))
    }

    private fun buildSignedOcspResponse(
        signingKey: java.security.PrivateKey,
        caCert: X509Certificate,
        leafSerial: BigInteger,
        revokedAtMs: Long?,
        nowMs: Long,
    ): ByteArray {
        // OpenJDK/Android PKIXRevocationChecker constructs CertId using SHA-1 (RFC 6960 default).
        val sha1 = MessageDigest.getInstance("SHA-1")
        val issuerNameHash = sha1.digest(caCert.subjectX500Principal.encoded)
        val issuerKeyBits = extractSpkiPublicKeyBytes(caCert.publicKey.encoded)
        val issuerKeyHash = sha1.digest(issuerKeyBits)

        val hashAlg = derSeq(derOid("1.3.14.3.2.26"), derNull()) // SHA-1
        val certId = derSeq(
            hashAlg,
            derOctetString(issuerNameHash),
            derOctetString(issuerKeyHash),
            derInteger(leafSerial),
        )
        val certStatus = if (revokedAtMs == null) {
            // good [0] IMPLICIT NULL
            byteArrayOf(0x80.toByte(), 0x00)
        } else {
            // revoked [1] IMPLICIT RevokedInfo { revocationTime GeneralizedTime }
            derTagged(0xA1, derGeneralizedTime(revokedAtMs))
        }
        val singleResponse = derSeq(
            certId,
            certStatus,
            derGeneralizedTime(nowMs - 300_000L),
            derTagged(0xA0, derGeneralizedTime(nowMs + 3_600_000L)),
        )
        val responseData = derSeq(
            derTagged(0xA1, caCert.subjectX500Principal.encoded), // ResponderID byName
            derGeneralizedTime(nowMs - 300_000L),
            derSeq(singleResponse),
        )
        val sigAlg = derSeq(derOid("1.2.840.10045.4.3.2"))
        val sigBytes = Signature.getInstance("SHA256withECDSA").run {
            initSign(signingKey)
            update(responseData)
            sign()
        }
        val basicResp = derSeq(responseData, sigAlg, derBitString(sigBytes, unusedBits = 0))
        val respBytes = derSeq(derOid("1.3.6.1.5.5.7.48.1.1"), derOctetString(basicResp))
        // OCSPResponseStatus.successful (0) = ENUMERATED 0x0A 0x01 0x00
        return derSeq(byteArrayOf(0x0A, 0x01, 0x00), derTagged(0xA0, respBytes))
    }

    private fun extractSpkiPublicKeyBytes(spki: ByteArray): ByteArray {
        // SPKI ::= SEQUENCE { algorithm AlgorithmIdentifier, subjectPublicKey BIT STRING }
        var pos = skipTagAndLength(spki, 0) // enter outer SEQUENCE
        pos = skipElement(spki, pos) // skip AlgorithmIdentifier
        assertEquals(0x03, spki[pos].toInt() and 0xFF)
        val (contentStart, contentLen) = readTagAndLength(spki, pos)
        // Skip leading unused-bits byte inside BIT STRING.
        return spki.copyOfRange(contentStart + 1, contentStart + contentLen)
    }

    private fun skipTagAndLength(buf: ByteArray, offset: Int): Int = readTagAndLength(buf, offset).first

    private fun skipElement(buf: ByteArray, offset: Int): Int {
        val (start, len) = readTagAndLength(buf, offset)
        return start + len
    }

    private fun readTagAndLength(buf: ByteArray, offset: Int): Pair<Int, Int> {
        val firstLen = buf[offset + 1].toInt() and 0xFF
        if (firstLen < 0x80) {
            return (offset + 2) to firstLen
        }
        val numBytes = firstLen and 0x7F
        var len = 0
        for (i in 0 until numBytes) {
            len = (len shl 8) or (buf[offset + 2 + i].toInt() and 0xFF)
        }
        return (offset + 2 + numBytes) to len
    }

    private fun derExtension(oid: String, critical: Boolean, value: ByteArray): ByteArray {
        val parts = mutableListOf(derOid(oid))
        if (critical) parts.add(derBoolean(true))
        parts.add(derOctetString(value))
        return derSeq(*parts.toTypedArray())
    }

    private fun derNameCn(cn: String): ByteArray {
        val atv = derSeq(derOid("2.5.4.3"), derTagged(0x0C, cn.toByteArray(StandardCharsets.UTF_8)))
        return derSeq(derTagged(0x31, atv))
    }

    private fun derSeq(vararg items: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        for (item in items) out.write(item)
        return derTagged(0x30, out.toByteArray())
    }

    private fun derBoolean(v: Boolean): ByteArray = byteArrayOf(0x01, 0x01, if (v) 0xFF.toByte() else 0x00)
    private fun derNull(): ByteArray = byteArrayOf(0x05, 0x00)
    private fun derInteger(v: BigInteger): ByteArray = derTagged(0x02, v.toByteArray())
    private fun derOctetString(bytes: ByteArray): ByteArray = derTagged(0x04, bytes)
    private fun derBitString(bytes: ByteArray, unusedBits: Int): ByteArray =
        derTagged(0x03, byteArrayOf(unusedBits.toByte()) + bytes)

    private fun derOid(oid: String): ByteArray {
        val arcs = oid.split('.').map { it.toInt() }
        val out = ByteArrayOutputStream()
        out.write(arcs[0] * 40 + arcs[1])
        for (i in 2 until arcs.size) {
            var v = arcs[i]
            val stack = IntArray(8)
            var len = 0
            stack[len++] = v and 0x7F
            v = v ushr 7
            while (v > 0) {
                stack[len++] = (v and 0x7F) or 0x80
                v = v ushr 7
            }
            for (j in len - 1 downTo 0) out.write(stack[j])
        }
        return derTagged(0x06, out.toByteArray())
    }

    private fun derUtcTime(epochMs: Long): ByteArray {
        val fmt = SimpleDateFormat("yyMMddHHmmss'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        return derTagged(0x17, fmt.format(Date(epochMs)).toByteArray(StandardCharsets.US_ASCII))
    }

    private fun derGeneralizedTime(epochMs: Long): ByteArray {
        val fmt = SimpleDateFormat("yyyyMMddHHmmss'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        return derTagged(0x18, fmt.format(Date(epochMs)).toByteArray(StandardCharsets.US_ASCII))
    }

    private fun derTagged(tag: Int, content: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(tag)
        val len = content.size
        when {
            len < 0x80 -> out.write(len)
            len < 0x100 -> {
                out.write(0x81)
                out.write(len)
            }
            len < 0x10000 -> {
                out.write(0x82)
                out.write(len ushr 8)
                out.write(len and 0xFF)
            }
            else -> throw IllegalArgumentException("DER length too large: $len")
        }
        out.write(content)
        return out.toByteArray()
    }

    private fun directChildren(parent: Element, tagName: String): List<Element> {
        val result = mutableListOf<Element>()
        val nodes = parent.childNodes
        for (i in 0 until nodes.length) {
            val node = nodes.item(i)
            if (node is Element && node.tagName == tagName) {
                result.add(node)
            }
        }
        return result
    }
}
