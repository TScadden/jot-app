package com.notel.notel.playground.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.Instant

class StagingStepsPreviewPolicyTest {
    @Test fun exactSourceAndBoundedWindow() {
        assertEquals(emptySet<String>(), StagingStepsPreviewPolicy.originPackages("phone"))
        assertEquals(setOf("com.ouraring.oura"), StagingStepsPreviewPolicy.originPackages("oura"))
        assertEquals(setOf("com.fitbit.FitbitMobile"), StagingStepsPreviewPolicy.originPackages("googleHealth"))
        assertEquals(setOf("com.garmin.android.apps.connectmobile"), StagingStepsPreviewPolicy.originPackages("garmin"))
        assertEquals(setOf("com.sec.android.app.shealth"), StagingStepsPreviewPolicy.originPackages("galaxy"))
        assertEquals(setOf("com.withings.wiscale2"), StagingStepsPreviewPolicy.originPackages("withings"))
        assertNull(StagingStepsPreviewPolicy.originPackages("untrusted"))
        assertNull(StagingStepsPreviewPolicy.originPackages("com.fitbit.FitbitMobile"))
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

    @Test fun eachTrackerOriginFailsClosed() {
        for (source in listOf("oura", "googleHealth", "garmin", "galaxy", "withings")) {
            val origin = StagingStepsPreviewPolicy.originPackages(source)!!
            assertEquals(mapOf("status" to "data", "steps" to 23L),
                StagingStepsPreviewPolicy.result(source, 23L, origin))
            for (actual in listOf(emptySet(), setOf("synthetic.other"), origin + "synthetic.other")) {
                assertEquals(mapOf("status" to "unavailable"),
                    StagingStepsPreviewPolicy.result(source, 23L, actual))
            }
        }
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
