package app.xiangyue.phase.nativecore

import android.content.Context
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Test

/**
 * Verifies that the JVM support AAR for Rust `rustls-platform-verifier` is bundled in the
 * Android app classpath and exposes the exact JNI class/method/field contract expected by
 * `rustls-platform-verifier` 0.6.x.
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
    }
}
