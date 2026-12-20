package com.notel.notel

import java.util.ArrayDeque
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WatchPhoneAskFlightTest {
    @Test fun queuedForegroundAskCoalescesManualAndPeriodicRequests() {
        val flight = WatchPhoneAskFlight()
        val queued = ArrayDeque<Runnable>()
        val executor = Executor { queued.add(it) }
        var sends = 0
        assertTrue(flight.enqueue(executor) {
            sends++
            assertFalse(flight.runNow { sends++ })
        })
        assertFalse(flight.enqueue(executor) { sends++ })
        assertFalse(flight.runNow { sends++ })
        assertEquals(1, queued.size)
        queued.remove().run()
        assertTrue(flight.runNow { sends++ })
        assertEquals(2, sends)
    }

    @Test fun rejectedOrThrowingDispatchDoesNotStrandFutureAsks() {
        val flight = WatchPhoneAskFlight()
        assertFalse(flight.enqueue(Executor { throw RejectedExecutionException() }) {
            error("rejected task must not run")
        })
        val executor = Executor { it.run() }
        val result = runCatching { flight.enqueue(executor) { error("failed ask") } }
        assertTrue(result.isFailure)
        assertTrue(flight.runNow { })
    }
}
