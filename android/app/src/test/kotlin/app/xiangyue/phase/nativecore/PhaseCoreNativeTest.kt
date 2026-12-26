package app.xiangyue.phase.nativecore

import org.junit.Assert.assertEquals
import org.junit.Test

class PhaseCoreNativeTest {
    @Test
    fun network_switch_emits_single_evict_and_wake_without_duplicate_followup() {
        val tracker = NetworkStateTracker()
        tracker.seed(handle = 100L, transportsMask = 1, validated = true, proxySignature = ":-1:")

        // Switch Wi-Fi (100, mask=1) -> Cellular (200, mask=2) with capabilities & proxy already seeded.
        assertEquals(
            NetworkTransitionAction.EVICT_AND_WAKE,
            tracker.onAvailable(
                handle = 200L,
                transportsMask = 2,
                validated = true,
                proxySignature = "10.0.0.1:8080:",
            ),
        )
        // Immediate follow-up callbacks for the same network/state must not double-trigger.
        assertEquals(
            NetworkTransitionAction.NONE,
            tracker.onCapabilitiesChanged(handle = 200L, transportsMask = 2, validated = true),
        )
        assertEquals(
            NetworkTransitionAction.NONE,
            tracker.onLinkPropertiesChanged(handle = 200L, proxySignature = "10.0.0.1:8080:"),
        )
        // Late onLost from previous network handle (100) must be ignored.
        assertEquals(
            NetworkTransitionAction.NONE,
            tracker.onLost(100L),
        )
    }

    @Test
    fun losing_active_network_evicts_pool_only_without_waking_offline_retries() {
        val tracker = NetworkStateTracker()
        tracker.seed(handle = 312L, transportsMask = 6, validated = true, proxySignature = ":-1:")

        // Going offline evicts dead sockets but must NOT wake retries into guaranteed offline failure.
        assertEquals(
            NetworkTransitionAction.EVICT_POOL_ONLY,
            tracker.onLost(312L),
        )

        // When network returns, onAvailable wakes retries immediately.
        assertEquals(
            NetworkTransitionAction.EVICT_AND_WAKE,
            tracker.onAvailable(
                handle = 313L,
                transportsMask = 6,
                validated = true,
                proxySignature = ":-1:",
            ),
        )
    }

    @Test
    fun notifies_on_transport_switch_and_validation_recovery_only() {
        val tracker = NetworkStateTracker()
        tracker.seed(handle = 312L, transportsMask = 5, validated = true, proxySignature = ":-1:")

        // Underlying transport switch (Wi-Fi|VPN -> Cellular|VPN) under persistent VPN handle.
        assertEquals(
            NetworkTransitionAction.EVICT_AND_WAKE,
            tracker.onCapabilitiesChanged(handle = 312L, transportsMask = 6, validated = true),
        )

        // Dropping validation (dead zone start) does not wake retries while offline.
        assertEquals(
            NetworkTransitionAction.NONE,
            tracker.onCapabilitiesChanged(handle = 312L, transportsMask = 6, validated = false),
        )

        // Validation rising edge (false -> true) wakes retries immediately on same transport.
        assertEquals(
            NetworkTransitionAction.EVICT_AND_WAKE,
            tracker.onCapabilitiesChanged(handle = 312L, transportsMask = 6, validated = true),
        )

        // Steady validated callbacks (e.g. signal/bandwidth updates) do not churn pool.
        assertEquals(
            NetworkTransitionAction.NONE,
            tracker.onCapabilitiesChanged(handle = 312L, transportsMask = 6, validated = true),
        )

        // Proxy update on active network triggers eviction + wakeup.
        assertEquals(
            NetworkTransitionAction.EVICT_AND_WAKE,
            tracker.onLinkPropertiesChanged(handle = 312L, proxySignature = "127.0.0.1:7890:"),
        )
    }
}
