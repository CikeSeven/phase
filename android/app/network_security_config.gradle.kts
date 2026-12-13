import com.android.build.api.variant.ApplicationAndroidComponentsExtension
import java.util.zip.ZipFile
import javax.xml.XMLConstants
import javax.xml.parsers.DocumentBuilderFactory
import javax.xml.transform.OutputKeys
import javax.xml.transform.TransformerFactory
import javax.xml.transform.dom.DOMSource
import javax.xml.transform.stream.StreamResult
import org.gradle.api.GradleException
import org.gradle.api.tasks.testing.Test
import org.gradle.process.CommandLineArgumentProvider
import org.w3c.dom.Document
import org.w3c.dom.Element

/**
 * Merges the CCADB HTTP CRL cleartext allowlist bundled in `org.rustls:rustls-platform-verifier`
 * with the app's local loopback overlay (`src/main/network_security_config_local.xml`) into a
 * single generated `@xml/network_security_config` resource.
 *
 * Android resource merging replaces identically named XML files whole-file rather than merging
 * their contents, so defining a static `src/main/res/xml/network_security_config.xml` would wipe
 * out the AAR's CRL domains and break `PKIXRevocationChecker` on OCSP-less certificates.
 */
abstract class MergeNetworkSecurityConfigTask : DefaultTask() {
    @get:InputFiles
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val verifierAarFiles: ConfigurableFileCollection

    @get:InputFile
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val localOverlayConfig: RegularFileProperty

    @get:OutputDirectory
    abstract val outputResDir: DirectoryProperty

    @TaskAction
    fun generate() {
        val aarFiles = verifierAarFiles.files
        if (aarFiles.size != 1) {
            throw GradleException(
                "Expected exactly 1 rustls-platform-verifier AAR, found ${aarFiles.size}: $aarFiles",
            )
        }
        val aarFile = aarFiles.single()
        val upstreamBytes = ZipFile(aarFile).use { zip ->
            val entry = zip.getEntry(AAR_CONFIG_ENTRY)
                ?: throw GradleException("$AAR_CONFIG_ENTRY not found in ${aarFile.name}")
            zip.getInputStream(entry).use { it.readBytes() }
        }

        val baseDoc = parseXml(upstreamBytes, "${aarFile.name}!$AAR_CONFIG_ENTRY")
        val baseRoot = requireRoot(baseDoc, "${aarFile.name}!$AAR_CONFIG_ENTRY")
        val baseConfigs = directChildElements(baseRoot).filter { it.tagName == "base-config" }
        if (baseConfigs.size != 1 ||
            baseConfigs.single().getAttribute("cleartextTrafficPermitted") != "false"
        ) {
            throw GradleException(
                "Unexpected <base-config> in ${aarFile.name}!$AAR_CONFIG_ENTRY",
            )
        }

        val seenDomains = linkedSetOf<String>()
        for (child in directChildElements(baseRoot)) {
            if (child.tagName == "domain-config") {
                collectDomains(child, seenDomains, "${aarFile.name}!$AAR_CONFIG_ENTRY")
            }
        }
        if (seenDomains.isEmpty()) {
            throw GradleException(
                "No CCADB CRL <domain> entries found in ${aarFile.name}!$AAR_CONFIG_ENTRY",
            )
        }

        val overlayFile = localOverlayConfig.get().asFile
        val overlayDoc = parseXml(overlayFile.readBytes(), overlayFile.name)
        val overlayRoot = requireRoot(overlayDoc, overlayFile.name)
        val overlayChildren = directChildElements(overlayRoot)
        if (overlayChildren.isEmpty()) {
            throw GradleException("${overlayFile.name} must declare at least one <domain-config>")
        }
        for (child in overlayChildren) {
            if (child.tagName != "domain-config") {
                throw GradleException(
                    "${overlayFile.name} may only contain <domain-config> elements, found <${child.tagName}>",
                )
            }
            val added = collectDomains(child, seenDomains, overlayFile.name)
            if (added == 0) {
                throw GradleException(
                    "<domain-config> in ${overlayFile.name} must declare at least one <domain>",
                )
            }
            baseRoot.appendChild(baseDoc.importNode(child, true))
        }

        val outFile = outputResDir.file("xml/network_security_config.xml").get().asFile
        outFile.parentFile.mkdirs()
        val transformer = TransformerFactory.newInstance().newTransformer().apply {
            setOutputProperty(OutputKeys.ENCODING, "UTF-8")
            setOutputProperty(OutputKeys.INDENT, "yes")
            setOutputProperty("{http://xml.apache.org/xslt}indent-amount", "2")
        }
        outFile.outputStream().use { stream ->
            transformer.transform(DOMSource(baseDoc), StreamResult(stream))
        }
    }

    private fun parseXml(bytes: ByteArray, label: String): Document {
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = false
            setFeature(XMLConstants.FEATURE_SECURE_PROCESSING, true)
            setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
        }
        return runCatching {
            factory.newDocumentBuilder().parse(bytes.inputStream())
        }.getOrElse { err ->
            throw GradleException("Failed to parse $label: ${err.message}", err)
        }
    }

    private fun requireRoot(doc: Document, label: String): Element {
        val root = doc.documentElement
        if (root == null || root.tagName != "network-security-config") {
            throw GradleException("Root element of $label must be <network-security-config>")
        }
        return root
    }

    private fun directChildElements(parent: Element): List<Element> {
        val result = mutableListOf<Element>()
        val children = parent.childNodes
        for (i in 0 until children.length) {
            val node = children.item(i)
            if (node is Element) {
                result.add(node)
            }
        }
        return result
    }

    private fun collectDomains(
        domainConfig: Element,
        seenDomains: MutableSet<String>,
        label: String,
    ): Int {
        val domains = domainConfig.getElementsByTagName("domain")
        var count = 0
        for (i in 0 until domains.length) {
            val domain = domains.item(i).textContent.trim().lowercase()
            if (domain.isEmpty()) {
                throw GradleException("Empty <domain> entry in $label")
            }
            if (!seenDomains.add(domain)) {
                throw GradleException(
                    "Duplicate <domain> '$domain' while merging network_security_config ($label)",
                )
            }
            count++
        }
        return count
    }

    companion object {
        private const val AAR_CONFIG_ENTRY = "res/xml/network_security_config.xml"
    }
}

class MergedNetworkSecurityConfigArgProvider(
    @get:InputFile
    @get:PathSensitive(PathSensitivity.NONE)
    val configFile: Provider<RegularFile>,
) : CommandLineArgumentProvider {
    override fun asArguments(): Iterable<String> = listOf(
        "-Dphase.mergedNetworkSecurityConfig=${configFile.get().asFile.absolutePath}",
    )
}

val verifierAarConfiguration = configurations.named("rustlsPlatformVerifierAar")
val androidComponentsExt = extensions.getByType(ApplicationAndroidComponentsExtension::class.java)

androidComponentsExt.onVariants { variant ->
    val variantCap = variant.name.replaceFirstChar { it.uppercaseChar() }
    val mergeNetworkSecurityConfig = tasks.register<MergeNetworkSecurityConfigTask>(
        "generate${variantCap}NetworkSecurityConfig",
    ) {
        verifierAarFiles.from(verifierAarConfiguration)
        localOverlayConfig.set(
            layout.projectDirectory.file("src/main/network_security_config_local.xml"),
        )
    }
    variant.sources.res?.addGeneratedSourceDirectory(
        mergeNetworkSecurityConfig,
        MergeNetworkSecurityConfigTask::outputResDir,
    )
    val mergedConfigFile = mergeNetworkSecurityConfig.flatMap {
        it.outputResDir.file("xml/network_security_config.xml")
    }
    tasks.withType<Test>().configureEach {
        if (name == "test${variantCap}UnitTest") {
            dependsOn(mergeNetworkSecurityConfig)
            jvmArgumentProviders.add(MergedNetworkSecurityConfigArgProvider(mergedConfigFile))
        }
    }
}
