package com.notel.notel.playground.flutter.health_connect_bridge

import org.junit.Assert.assertEquals
import org.junit.Test

class HealthCaptureClaimsTest {
    @Test fun serializesEnginesAndIgnoresForeignOrStaleReleases() {
        val claims = HealthCaptureClaims()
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
        val claims = HealthCaptureClaims()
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
}
