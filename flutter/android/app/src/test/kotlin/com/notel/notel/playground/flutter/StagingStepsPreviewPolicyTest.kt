package com.notel.notel.playground.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.Instant

class StagingStepsPreviewPolicyTest {
    @Test fun exactSourceAndBoundedWindow() {
        assertEquals(emptySet<String>(), StagingStepsPreviewPolicy.originPackages("phone"))
        assertEquals(setOf("com.ouraring.oura"), StagingStepsPreviewPolicy.originPackages("oura"))
        assertNull(StagingStepsPreviewPolicy.originPackages("garmin"))
        assertNull(StagingStepsPreviewPolicy.originPackages(null))
        val end = Instant.parse("2027-01-01T18:00:00Z")
        assertEquals(Instant.parse("2026-12-31T18:00:00Z"), StagingStepsPreviewPolicy.startOfWindow(end))
    }

    @Test fun zeroMissingAndInvalidAreDistinct() {
        val oura = setOf("com.ouraring.oura")
        assertEquals(mapOf("status" to "data", "steps" to 0L),
            StagingStepsPreviewPolicy.result("oura", 0L, oura))
        assertEquals(mapOf("status" to "no_data"),
            StagingStepsPreviewPolicy.result("oura", null, emptySet()))
        assertEquals(mapOf("status" to "unavailable"),
            StagingStepsPreviewPolicy.result("oura", -1L, oura))
        assertEquals(mapOf("status" to "no_data"),
            StagingStepsPreviewPolicy.result("phone", null, emptySet()))
    }

    @Test fun rejectsWrongOrMissingOuraProvenance() {
        for (origins in listOf(emptySet(), setOf("synthetic.other"),
                setOf("com.ouraring.oura", "synthetic.other"))) {
            assertEquals(mapOf("status" to "unavailable"),
                StagingStepsPreviewPolicy.result("oura", 500L, origins))
        }
        assertEquals(mapOf("status" to "data", "steps" to 500L),
            StagingStepsPreviewPolicy.result("oura", 500L, setOf("com.ouraring.oura")))
        assertEquals(mapOf("status" to "data", "steps" to 500L),
            StagingStepsPreviewPolicy.result("phone", 500L, setOf("synthetic.one", "synthetic.two")))
    }
}
