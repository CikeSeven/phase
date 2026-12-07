package app.xiangyue.phase.execution

import app.xiangyue.phase.accessibility.DeviceActionQueue
import kotlinx.coroutines.*
import org.junit.Assert.*
import org.junit.Test

class DeviceActionQueueTest {
    @Test fun serializesActionAndObservationAndDropsCancelledWaiters() = runBlocking {
        val queue = DeviceActionQueue()
        val gate = CompletableDeferred<Unit>()
        val entered = CompletableDeferred<Unit>()
        val order = mutableListOf<String>()
        val first = launch { queue.withLock { order.add("first-action"); entered.complete(Unit); gate.await(); order.add("first-observation") } }
        entered.await()
        val cancelled = launch { queue.withLock { order.add("cancelled-action") } }
        val next = launch { queue.withLock { order.add("next-action") } }
        yield(); cancelled.cancelAndJoin()
        assertEquals(listOf("first-action"), order)
        gate.complete(Unit); first.join(); next.join()
        assertEquals(listOf("first-action", "first-observation", "next-action"), order)
    }
    @Test fun exceptionReleasesQueue() = runBlocking {
        val queue = DeviceActionQueue()
        try { queue.withLock { throw IllegalStateException("fixture") } } catch (_: IllegalStateException) {}
        assertEquals("next", queue.withLock { "next" })
    }
}
