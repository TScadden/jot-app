package com.notel.notel.playground.flutter

import java.time.Instant
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WatchRefreshListenerTest {
    private val receivedAt = Instant.parse("2026-12-13T00:30:00Z")
    private val zone = ZoneId.of("America/Denver")
    private val now = receivedAt.toEpochMilli()
    private val today = "2026-12-12"

    // onMessageReceived returns before enqueue whenever the wire gate is null.
    private fun input(payload: String) =
        WatchRefreshListener.askInputData(payload.encodeToByteArray(), "watch-node", receivedAt, zone)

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

    @Test fun unquotedDateCannotEnqueue() {
        assertNull(input("""{"v":1,"date":$today,"requestedAtMs":$now}"""))
    }

    @Test fun octalVersionCannotEnqueue() {
        assertNull(input("""{"v":01,"date":"$today","requestedAtMs":$now}"""))
    }

    @Test fun trailingContentCannotEnqueue() {
        assertNull(input("""{"v":1,"date":"$today","requestedAtMs":$now}extra"""))
        assertNull(input("""{"v":1,"date":"$today","requestedAtMs":$now} {}"""))
    }

    @Test fun invalidUtf8CannotEnqueue() {
        val prefix = """{"v":1,"date":"$today","requestedAtMs":$now,"extra":""" + "\""
        val bytes = prefix.encodeToByteArray() + byteArrayOf(0xC0.toByte()) + "\"}".encodeToByteArray()
        assertNull(WatchRefreshListener.askInputData(bytes, "watch-node", receivedAt, zone))
    }

    @Test fun differentLocalDateAndFarFutureTimestampCannotEnqueue() {
        assertNull(input("""{"v":1,"date":"2026-12-13","requestedAtMs":$now}"""))
        assertNull(input("""{"v":1,"date":"$today","requestedAtMs":${now + 60_001}}"""))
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
