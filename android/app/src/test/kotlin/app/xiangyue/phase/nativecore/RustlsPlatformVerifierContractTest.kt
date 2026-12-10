package app.xiangyue.phase.nativecore

import android.content.Context
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Verifies that the JVM support AAR for Rust `rustls-platform-verifier` is bundled in the
 * Android app classpath, exposes the exact JNI class/method/field contract expected by
 * `rustls-platform-verifier` 0.7.x, and merges its CCADB CRL `network_security_config` so
 * Android `PKIXRevocationChecker` can fetch HTTP CRLs for OCSP-less certificates (e.g. Let's Encrypt).
 */
class RustlsPlatformVerifierContractTest {
    @Test
    fun certificateVerifierJniContractIsPresent() {
        val verifierClass = Class.forName("org.rustls.platformverifier.CertificateVerifier")
        val resultClass = Class.forName("org.rustls.platformverifier.VerificationResult")

        val verifyMethod = verifierClass.getDeclaredMethod(
            "verifyCertificateChain",
            Context::class.java,
            String::class.java,
            String::class.java,
            Array<String>::class.java,
            ByteArray::class.java,
            java.lang.Long.TYPE,
            Array<ByteArray>::class.java,
        )
        assertNotNull(verifyMethod)
        assertEquals(resultClass, verifyMethod.returnType)

        val codeField = resultClass.getDeclaredField("code")
        assertEquals(Integer.TYPE, codeField.type)

        val messageField = resultClass.getDeclaredField("message")
        assertEquals(String::class.java, messageField.type)
    }

    @Test
    fun bundledNetworkSecurityConfigResourceIsGenerated() {
        val xmlRClass = Class.forName("org.rustls.platformverifier.R\$xml")
        val field = xmlRClass.getDeclaredField("network_security_config")
        assertEquals(Integer.TYPE, field.type)

        val cargoLock = File("../../native/phase_core/Cargo.lock")
        assertTrue("native/phase_core/Cargo.lock must exist", cargoLock.isFile)
        val lockText = cargoLock.readText()
        assertTrue(
            "Cargo.lock should pin rustls-platform-verifier-android 0.2.x",
            Regex("""name = "rustls-platform-verifier-android"\s+version = "0\.2\.""").containsMatchIn(lockText),
        )
    }
}
