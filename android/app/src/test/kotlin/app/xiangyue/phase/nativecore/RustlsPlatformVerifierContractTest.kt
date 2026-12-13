package app.xiangyue.phase.nativecore

import android.content.Context
import java.io.File
import javax.xml.XMLConstants
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Document
import org.w3c.dom.Element

/**
 * Verifies that the JVM support AAR for Rust `rustls-platform-verifier` is bundled in the
 * Android app classpath, exposes the exact JNI class/method/field contract expected by
 * `rustls-platform-verifier` 0.7.x, and generates a merged `@xml/network_security_config`
 * preserving both CCADB HTTP CRL domains (e.g. Let's Encrypt) and local loopback preview hosts.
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

    @Test
    fun mergedNetworkSecurityConfigPreservesCcadbCrlAndLoopbackDomains() {
        val mergedPath = System.getProperty("phase.mergedNetworkSecurityConfig")
        assertNotNull(
            "Gradle unit test task must pass -Dphase.mergedNetworkSecurityConfig",
            mergedPath,
        )
        val mergedFile = File(mergedPath!!)
        assertTrue("Merged network_security_config.xml must exist: $mergedPath", mergedFile.isFile)

        val doc = parseXml(mergedFile)
        val root = doc.documentElement
        assertEquals("network-security-config", root.tagName)

        val baseConfigs = directChildren(root, "base-config")
        assertEquals("Android allows at most one <base-config>", 1, baseConfigs.size)
        assertEquals(
            "External cleartext HTTP must remain disabled by default",
            "false",
            baseConfigs.single().getAttribute("cleartextTrafficPermitted"),
        )

        val cleartextDomains = linkedMapOf<String, String>()
        for (domainConfig in directChildren(root, "domain-config")) {
            assertEquals("true", domainConfig.getAttribute("cleartextTrafficPermitted"))
            val domains = domainConfig.getElementsByTagName("domain")
            for (i in 0 until domains.length) {
                val el = domains.item(i) as Element
                val host = el.textContent.trim().lowercase()
                assertFalse("Duplicate domain '$host' breaks Android XmlConfigSource", cleartextDomains.containsKey(host))
                cleartextDomains[host] = el.getAttribute("includeSubdomains")
            }
        }

        // Local loopback hosts for in-app HTML preview server.
        assertEquals("false", cleartextDomains["127.0.0.1"])
        assertEquals("false", cleartextDomains["localhost"])

        // Upstream CCADB HTTP CRL hosts from org.rustls:rustls-platform-verifier AAR.
        val expectedCrlHosts = listOf(
            "ye2.c.lencr.org",
            "ye.c.lencr.org",
            "x1.c.lencr.org",
            "x2.c.lencr.org",
            "c.pki.goog",
        )
        for (host in expectedCrlHosts) {
            assertEquals(
                "Merged network_security_config.xml must retain CCADB CRL host $host",
                "true",
                cleartextDomains[host],
            )
        }
        assertTrue(
            "Expected full CCADB CRL allowlist (>= 50 domains), got ${cleartextDomains.size}",
            cleartextDomains.size >= 50,
        )
    }

    @Test
    fun staticResXmlDoesNotShadowMergedNetworkSecurityConfig() {
        for (variant in listOf("main", "debug", "profile", "release")) {
            val staticConfig = File("src/$variant/res/xml/network_security_config.xml")
            assertFalse(
                "Static ${staticConfig.path} would override the merged AAR CRL config; edit src/main/network_security_config_local.xml instead",
                staticConfig.exists(),
            )
        }

        val overlayFile = File("src/main/network_security_config_local.xml")
        assertTrue("Local overlay config must exist", overlayFile.isFile)
        val overlayDoc = parseXml(overlayFile)
        val overlayRoot = overlayDoc.documentElement
        assertEquals("network-security-config", overlayRoot.tagName)
        assertTrue(
            "Local overlay must not declare <base-config>",
            directChildren(overlayRoot, "base-config").isEmpty(),
        )
        val localHosts = mutableSetOf<String>()
        for (domainConfig in directChildren(overlayRoot, "domain-config")) {
            val domains = domainConfig.getElementsByTagName("domain")
            for (i in 0 until domains.length) {
                localHosts.add(domains.item(i).textContent.trim().lowercase())
            }
        }
        assertEquals(setOf("127.0.0.1", "localhost"), localHosts)
    }

    private fun parseXml(file: File): Document {
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = false
            setFeature(XMLConstants.FEATURE_SECURE_PROCESSING, true)
            setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
        }
        return factory.newDocumentBuilder().parse(file)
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
