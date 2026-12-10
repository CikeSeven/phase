package app.xiangyue.phase.nativecore

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Process-wide JNI bridge into `libphase_core.so` for:
 * 1. Initializing `rustls-platform-verifier` with the Android Application [Context] so TLS
 *    validates against Android TrustManager & user-installed enterprise CAs.
 * 2. Registering a process-wide [ConnectivityManager.NetworkCallback] that survives outside
 *    foreground service runs, immediately evicting half-open Rust HTTP/2 sockets on network
 *    switches (Wi-Fi <-> 5G / VPN / Doze) and pushing live system HTTP proxy updates.
 */
object PhaseCoreNative {
    private const val TAG = "PhaseCoreNative"

    private val libraryLoaded = AtomicBoolean(false)
    private val bootstrapped = AtomicBoolean(false)

    @Volatile
    private var lastNetworkHandle: Long = -1L

    @Volatile
    private var lastProxySignature: String = ""

    @Volatile
    private var lastTransportsMask: Int = -1

    @Volatile
    private var networkChangeListener: (() -> Unit)? = null

    fun setNetworkChangeListener(listener: (() -> Unit)?) {
        networkChangeListener = listener
    }

    fun bootstrap(context: Context) {
        if (!bootstrapped.compareAndSet(false, true)) return
        val appContext = context.applicationContext ?: context
        if (ensureLoaded()) {
            runCatching { nativeInitAndroid(appContext) }
                .onFailure { Log.w(TAG, "nativeInitAndroid failed: ${it.javaClass.simpleName}: ${it.message}") }
        }
        registerProcessNetworkMonitor(appContext)
    }

    fun notifyNetworkChanged() {
        if (libraryLoaded.get()) {
            runCatching { nativeOnNetworkChanged() }
        }
        networkChangeListener?.invoke()
    }

    private fun ensureLoaded(): Boolean {
        if (libraryLoaded.get()) return true
        return runCatching {
            System.loadLibrary("phase_core")
            libraryLoaded.set(true)
            true
        }.getOrElse { err ->
            // Unit tests on Robolectric/JVM do not bundle Android arm64-v8a .so.
            Log.w(TAG, "phase_core JNI load skipped: ${err.javaClass.simpleName}")
            false
        }
    }

    private fun registerProcessNetworkMonitor(context: Context) {
        val cm = context.getSystemService(ConnectivityManager::class.java) ?: return
        // Seed initial active proxy snapshot before first request.
        runCatching {
            val active = cm.activeNetwork
            if (active != null) {
                lastNetworkHandle = active.networkHandle
                pushProxyFromLinkProperties(cm.getLinkProperties(active))
            }
        }

        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val handle = network.networkHandle
                if (handle != lastNetworkHandle) {
                    lastNetworkHandle = handle
                    notifyNetworkChanged()
                }
            }

            override fun onLost(network: Network) {
                if (network.networkHandle == lastNetworkHandle) {
                    lastNetworkHandle = -1L
                }
                notifyNetworkChanged()
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                if (pushProxyFromLinkProperties(linkProperties)) {
                    notifyNetworkChanged()
                }
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                val mask = transportsMask(caps)
                val previous = lastTransportsMask
                lastTransportsMask = mask
                if (previous != -1 && previous != mask) {
                    notifyNetworkChanged()
                }
            }
        }

        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                cm.registerDefaultNetworkCallback(callback)
            }
        }.onFailure { err ->
            Log.w(TAG, "registerDefaultNetworkCallback failed: ${err.javaClass.simpleName}")
        }
    }

    private fun pushProxyFromLinkProperties(props: LinkProperties?): Boolean {
        val proxy = props?.httpProxy
        val host = proxy?.host?.trim()?.takeIf { it.isNotEmpty() }
        val port = proxy?.port ?: -1
        val exclusions = proxy?.exclusionList ?: emptyArray()
        val sig = "${host ?: ""}:$port:${exclusions.joinToString(",")}"
        val changed = lastProxySignature.isNotEmpty() && lastProxySignature != sig
        lastProxySignature = sig
        if (libraryLoaded.get()) {
            runCatching {
                nativeSetSystemProxy(host, if (host != null && port > 0) port else -1, exclusions)
            }
        }
        return changed
    }

    private fun transportsMask(caps: NetworkCapabilities): Int {
        var mask = 0
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) mask = mask or 1
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) mask = mask or 2
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) mask = mask or 4
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) mask = mask or 8
        return mask
    }

    @JvmStatic
    private external fun nativeInitAndroid(context: Context)

    @JvmStatic
    private external fun nativeOnNetworkChanged()

    @JvmStatic
    private external fun nativeSetSystemProxy(host: String?, port: Int, exclusions: Array<String>)
}
