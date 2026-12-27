package app.xiangyue.phase.nativecore

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean

internal enum class NetworkTransitionAction {
    NONE,
    EVICT_POOL_ONLY,
    EVICT_AND_WAKE,
}

/**
 * Pure, lock-owned state tracker for [ConnectivityManager.NetworkCallback] transitions.
 *
 * Guarantees:
 * - Switching to a new active network handle emits a single [NetworkTransitionAction.EVICT_AND_WAKE]
 *   after seeding its transport mask / validation state, preventing double triggers from the
 *   immediate follow-up `onCapabilitiesChanged`.
 * - Losing the active network evicts stale sockets ([NetworkTransitionAction.EVICT_POOL_ONLY])
 *   without falsely waking backoff retries while offline; stale `onLost` for an already-replaced
 *   network handle is ignored.
 * - Validation recovery (`false -> true`) on the same transport/handle triggers
 *   [NetworkTransitionAction.EVICT_AND_WAKE] so retries resume immediately after cellular dead zones.
 */
internal class NetworkStateTracker {
    private var lastNetworkHandle: Long = -1L
    private var lastProxySignature: String = ""
    private var lastTransportsMask: Int = -1
    private var lastValidated: Boolean? = null

    fun seed(handle: Long, transportsMask: Int?, validated: Boolean?, proxySignature: String) {
        lastNetworkHandle = handle
        if (transportsMask != null) lastTransportsMask = transportsMask
        if (validated != null) lastValidated = validated
        lastProxySignature = proxySignature
    }

    fun onAvailable(
        handle: Long,
        transportsMask: Int?,
        validated: Boolean?,
        proxySignature: String?,
    ): NetworkTransitionAction {
        if (proxySignature != null) {
            lastProxySignature = proxySignature
        }
        if (handle == lastNetworkHandle) return NetworkTransitionAction.NONE
        lastNetworkHandle = handle
        lastTransportsMask = transportsMask ?: -1
        lastValidated = validated
        return NetworkTransitionAction.EVICT_AND_WAKE
    }

    fun onLost(handle: Long): NetworkTransitionAction {
        if (handle != lastNetworkHandle) return NetworkTransitionAction.NONE
        lastNetworkHandle = -1L
        lastTransportsMask = -1
        lastValidated = false
        return NetworkTransitionAction.EVICT_POOL_ONLY
    }

    fun onCapabilitiesChanged(
        handle: Long,
        transportsMask: Int,
        validated: Boolean,
    ): NetworkTransitionAction {
        if (lastNetworkHandle != -1L && handle != lastNetworkHandle) {
            return NetworkTransitionAction.NONE
        }
        val transportChanged = lastTransportsMask != -1 && lastTransportsMask != transportsMask
        val recoveredValidation = lastValidated == false && validated
        lastTransportsMask = transportsMask
        lastValidated = validated
        return if (transportChanged || recoveredValidation) {
            NetworkTransitionAction.EVICT_AND_WAKE
        } else {
            NetworkTransitionAction.NONE
        }
    }

    fun onLinkPropertiesChanged(handle: Long, proxySignature: String): NetworkTransitionAction {
        if (lastNetworkHandle != -1L && handle != lastNetworkHandle) {
            return NetworkTransitionAction.NONE
        }
        val changed = lastProxySignature.isNotEmpty() && lastProxySignature != proxySignature
        lastProxySignature = proxySignature
        return if (changed) {
            NetworkTransitionAction.EVICT_AND_WAKE
        } else {
            NetworkTransitionAction.NONE
        }
    }
}

/**
 * Process-wide JNI bridge into `libphase_core.so` for:
 * 1. Initializing [AndroidCertificateVerifier] JNI bindings so Rust TLS validates chains against
 *    Android `AndroidCAStore` / `X509TrustManagerExtensions` (system + user/enterprise CAs)
 *    without blocking online HTTP CRL fetches.
 * 2. Registering a process-wide [ConnectivityManager.NetworkCallback] that survives outside
 *    foreground service runs, immediately evicting half-open Rust HTTP/2 sockets on network
 *    switches (Wi-Fi <-> 5G / VPN / Doze / validation recovery) and pushing live system HTTP proxy updates.
 */
object PhaseCoreNative {
    private const val TAG = "PhaseCoreNative"

    private val libraryLoaded = AtomicBoolean(false)
    private val bootstrapped = AtomicBoolean(false)
    private val stateLock = Any()
    private val stateTracker = NetworkStateTracker()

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
        evictPoolOnly()
        networkChangeListener?.invoke()
    }

    private fun evictPoolOnly() {
        if (libraryLoaded.get()) {
            runCatching { nativeOnNetworkChanged() }
        }
    }

    private fun dispatchAction(action: NetworkTransitionAction) {
        when (action) {
            NetworkTransitionAction.NONE -> Unit
            NetworkTransitionAction.EVICT_POOL_ONLY -> evictPoolOnly()
            NetworkTransitionAction.EVICT_AND_WAKE -> notifyNetworkChanged()
        }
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
        // Seed initial active network & proxy snapshot before first request.
        runCatching {
            val active = cm.activeNetwork
            if (active != null) {
                val caps = cm.getNetworkCapabilities(active)
                val props = cm.getLinkProperties(active)
                synchronized(stateLock) {
                    val proxySig = syncProxyLocked(props)
                    stateTracker.seed(
                        handle = active.networkHandle,
                        transportsMask = caps?.let(::transportsMask),
                        validated = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
                        proxySignature = proxySig,
                    )
                }
            }
        }

        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val caps = runCatching { cm.getNetworkCapabilities(network) }.getOrNull()
                val props = runCatching { cm.getLinkProperties(network) }.getOrNull()
                val action = synchronized(stateLock) {
                    // Sync the new network's proxy snapshot before waking retries so requests never
                    // fire against the previous network's stale system proxy.
                    val proxySig = props?.let(::syncProxyLocked)
                    stateTracker.onAvailable(
                        handle = network.networkHandle,
                        transportsMask = caps?.let(::transportsMask),
                        validated = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
                        proxySignature = proxySig,
                    )
                }
                dispatchAction(action)
            }

            override fun onLost(network: Network) {
                val action = synchronized(stateLock) {
                    stateTracker.onLost(network.networkHandle)
                }
                dispatchAction(action)
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                val action = synchronized(stateLock) {
                    val proxySig = syncProxyLocked(linkProperties)
                    stateTracker.onLinkPropertiesChanged(network.networkHandle, proxySig)
                }
                dispatchAction(action)
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                val mask = transportsMask(caps)
                val validated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                val action = synchronized(stateLock) {
                    stateTracker.onCapabilitiesChanged(
                        handle = network.networkHandle,
                        transportsMask = mask,
                        validated = validated,
                    )
                }
                dispatchAction(action)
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

    private fun syncProxyLocked(props: LinkProperties?): String {
        val proxy = props?.httpProxy
        val host = proxy?.host?.trim()?.takeIf { it.isNotEmpty() }
        val port = proxy?.port ?: -1
        val exclusions = proxy?.exclusionList ?: emptyArray()
        val sig = "${host ?: ""}:$port:${exclusions.joinToString(",")}"
        if (libraryLoaded.get()) {
            runCatching {
                nativeSetSystemProxy(host, if (host != null && port > 0) port else -1, exclusions)
            }
        }
        return sig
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
