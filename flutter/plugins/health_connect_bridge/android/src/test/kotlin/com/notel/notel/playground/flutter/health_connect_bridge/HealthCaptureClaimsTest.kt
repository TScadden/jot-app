package com.notel.notel.playground.flutter.health_connect_bridge

import org.junit.Assert.assertEquals
import org.junit.Test

class HealthCaptureClaimsTest {
    @Test fun serializesEnginesAndIgnoresForeignOrStaleReleases() {
        val claims = HealthCaptureClaims(schedule = { _, _ -> })
        val first = Any()
        val second = Any()
        val grants = mutableListOf<Long>()
        claims.acquire(first) { grants.add(it) }
        claims.acquire(second) { grants.add(it) }
        val firstToken = grants.single()

        claims.release(second, firstToken)
        claims.release(first, firstToken + 1)
        assertEquals(listOf(firstToken), grants)

        claims.release(first, firstToken)
        assertEquals(2, grants.size)
        claims.acquire(first) { grants.add(it) }
        claims.release(first, firstToken)
        assertEquals(2, grants.size)
        claims.release(second, grants.last())
        assertEquals(3, grants.size)
    }

    @Test fun detachingAnEngineDropsItsQueuedAndActiveClaims() {
        val claims = HealthCaptureClaims(schedule = { _, _ -> })
        val first = Any()
        val second = Any()
        val third = Any()
        val granted = mutableListOf<Any>()
        claims.acquire(first) { granted.add(first) }
        claims.acquire(second) { granted.add(second) }
        claims.acquire(first) { granted.add(first) }
        claims.acquire(third) { granted.add(third) }

        claims.detach(second)
        assertEquals(listOf(first), granted)
        claims.detach(first)
        assertEquals(listOf(first, third), granted)
    }

    @Test fun aStalledHolderExpiresAndTheNextWaiterIsGranted() {
        val timers = mutableListOf<Pair<Long, () -> Unit>>()
        val claims = HealthCaptureClaims(maxHoldMs = 1_000L) { delay, action -> timers.add(delay to action) }
        val stalled = Any()
        val app = Any()
        val grants = mutableListOf<Pair<Any, Long>>()
        claims.acquire(stalled) { grants.add(stalled to it) }
        claims.acquire(app) { grants.add(app to it) }
        assertEquals(listOf(stalled), grants.map { it.first })
        assertEquals(1_000L, timers.single().first)

        timers.removeAt(0).second()
        assertEquals(listOf(stalled, app), grants.map { it.first })

        // The expired holder's late release must not free the new holder.
        claims.release(stalled, grants[0].second)
        val third = Any()
        claims.acquire(third) { grants.add(third to it) }
        assertEquals(2, grants.size)

        claims.release(app, grants[1].second)
        assertEquals(listOf(stalled, app, third), grants.map { it.first })
    }

    @Test fun anExpiryForAReleasedClaimDoesNothing() {
        val timers = mutableListOf<() -> Unit>()
        val claims = HealthCaptureClaims(maxHoldMs = 1_000L) { _, action -> timers.add(action) }
        val first = Any()
        val second = Any()
        val grants = mutableListOf<Long>()
        claims.acquire(first) { grants.add(it) }
        claims.release(first, grants.single())
        claims.acquire(second) { grants.add(it) }
        claims.acquire(first) { grants.add(it) }
        assertEquals(2, grants.size)

        timers[0]() // the first claim's stale timer
        assertEquals(2, grants.size)
        timers[1]() // the second claim's own timer
        assertEquals(3, grants.size)
    }
}
