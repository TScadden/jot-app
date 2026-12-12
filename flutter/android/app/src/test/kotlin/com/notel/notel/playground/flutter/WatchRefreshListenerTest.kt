package com.notel.notel.playground.flutter

import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WatchRefreshListenerTest {
    private val now = System.currentTimeMillis()
    private val today = LocalDate.now().toString()

    // onMessageReceived returns before enqueue whenever the wire gate is null.
    private fun input(payload: String) =
        WatchRefreshListener.askInputData(payload.encodeToByteArray(), "watch-node")

    @Test fun wrongNumericVersionCannotEnqueue() {
        assertNull(input("""{"v":2,"date":"$today","requestedAtMs":$now}"""))
    }

    @Test fun nonDateCannotEnqueue() {
        assertNull(input("""{"v":1,"date":"Dec 11","requestedAtMs":$now}"""))
    }

    @Test fun staleTimestampCannotEnqueue() {
        assertNull(input("""{"v":1,"date":"$today","requestedAtMs":${now - 3_600_000}}"""))
    }

    @Test fun missingTimestampCannotEnqueue() {
        assertNull(input("""{"v":1,"date":"$today"}"""))
    }

    @Test fun coercedValuesCannotEnqueue() {
        assertNull(input("""{"v":"1","date":"$today","requestedAtMs":$now}"""))
        assertNull(input("""{"v":1,"date":"$today","requestedAtMs":"$now"}"""))
        assertNull(input("""{"v":1,"date":"$today","requestedAtMs":$now.0}"""))
    }

    @Test fun validAskKeepsTheThreeStringInputs() {
        assertEquals(
            mapOf("version" to "1", "date" to today, "sourceNodeId" to "watch-node"),
            input("""{"v":1,"date":"$today","requestedAtMs":$now}"""),
        )
    }
}
