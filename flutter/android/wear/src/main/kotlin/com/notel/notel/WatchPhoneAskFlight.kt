package com.notel.notel

import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

/** An ask is best effort. Drop overlapping requests rather than retrying
 *  stale work or holding a queue across foreground/background entry points. */
internal class WatchPhoneAskFlight {
    private val pending = AtomicBoolean(false)

    fun enqueue(executor: Executor, work: () -> Unit): Boolean {
        if (!pending.compareAndSet(false, true)) return false
        return try {
            executor.execute { runClaimed(work) }
            true
        } catch (_: RejectedExecutionException) {
            pending.set(false)
            false
        }
    }

    fun runNow(work: () -> Unit): Boolean {
        if (!pending.compareAndSet(false, true)) return false
        runClaimed(work)
        return true
    }

    private fun runClaimed(work: () -> Unit) {
        try {
            work()
        } finally {
            pending.set(false)
        }
    }
}
