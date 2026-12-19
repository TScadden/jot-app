package com.notel.notel.playground.flutter.health_connect_bridge

import android.os.Handler
import android.os.Looper

/**
 * The Health Connect channel and Flutter engine lifecycle dispatch on the main thread.
 *
 * Watch freeze fix (Dec 19, 2026): a granted claim now expires after
 * [maxHoldMs]. Before, a claim was held until its engine released it or
 * detached. A capture that stalled inside a still-attached engine (a
 * background run whose Health Connect read never returned) held it for
 * the life of the process. Every later capture, the app-open one
 * included, queued behind it forever: no Health Connect read, no
 * biometrics POST, and the watch summary froze at its last server stamp
 * ("Synced 8 hr ago" on Heart, Dec 18). An expired holder's late release
 * is ignored by the token check, exactly like any stale release.
 */
internal class HealthCaptureClaims(
    private val maxHoldMs: Long = DEFAULT_MAX_HOLD_MS,
    private val schedule: (delayMs: Long, action: () -> Unit) -> Unit = ::postOnMain,
) {
    private data class Claim(val engine: Any, val token: Long, val grant: (Long) -> Unit)

    private val waiting = ArrayDeque<Claim>()
    private var active: Claim? = null
    private var nextToken = 0L

    fun acquire(engine: Any, grant: (Long) -> Unit) {
        waiting.addLast(Claim(engine, ++nextToken, grant))
        grantNext()
    }

    fun release(engine: Any, token: Long) {
        val held = active ?: return
        if (held.engine !== engine || held.token != token) return
        active = null
        grantNext()
    }

    fun detach(engine: Any) {
        waiting.removeAll { it.engine === engine }
        if (active?.engine === engine) {
            active = null
            grantNext()
        }
    }

    private fun expire(token: Long) {
        if (active?.token != token) return
        active = null
        grantNext()
    }

    private fun grantNext() {
        if (active != null) return
        val claim = waiting.removeFirstOrNull() ?: return
        active = claim
        schedule(maxHoldMs) { expire(claim.token) }
        claim.grant(claim.token)
    }

    companion object {
        /**
         * Longer than any honest capture: one Health Connect request times
         * out at 4m30s (HealthConnectService.requestTimeout), and the
         * WorkManager worker that runs background captures is stopped at
         * 10 minutes.
         */
        const val DEFAULT_MAX_HOLD_MS = 12 * 60_000L

        private val mainHandler by lazy { Handler(Looper.getMainLooper()) }

        private fun postOnMain(delayMs: Long, action: () -> Unit) {
            mainHandler.postDelayed({ action() }, delayMs)
        }
    }
}
