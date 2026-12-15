package com.notel.notel.playground.flutter.health_connect_bridge

/** The Health Connect channel and Flutter engine lifecycle dispatch on the main thread. */
internal class HealthCaptureClaims {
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

    private fun grantNext() {
        if (active != null) return
        val claim = waiting.removeFirstOrNull() ?: return
        active = claim
        claim.grant(claim.token)
    }
}
