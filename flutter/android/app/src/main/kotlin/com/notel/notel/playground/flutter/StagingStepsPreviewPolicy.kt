package com.notel.notel.playground.flutter

import java.time.Instant

/** Pure constraints for the one-shot local preview; no storage or I/O. */
internal object StagingStepsPreviewPolicy {
    const val OURA_PACKAGE = "com.ouraring.oura"
    const val WINDOW_SECONDS = 86400L

    fun originPackages(source: String?): Set<String>? = when (source) {
        "phone" -> emptySet()
        "oura" -> setOf(OURA_PACKAGE)
        "googleHealth" -> setOf("com.fitbit.FitbitMobile")
        "garmin" -> setOf("com.garmin.android.apps.connectmobile")
        "galaxy" -> setOf("com.sec.android.app.shealth")
        "withings" -> setOf("com.withings.wiscale2")
        else -> null
    }

    fun startOfWindow(end: Instant): Instant = end.minusSeconds(WINDOW_SECONDS)

    /** A source-filtered total must actually identify exactly the selected writer.
     * Missing records are distinct from a verified count of zero.
     * No source IDs or other data escape the returned UI result. */
    fun result(source: String?, count: Long?, actualOrigins: Set<String>): Map<String, Any> {
        val expected = originPackages(source) ?: return mapOf("status" to "unavailable")
        if (count == null) return mapOf("status" to "no_data")
        if (count < 0L || (expected.isNotEmpty() && actualOrigins != expected)) {
            return mapOf("status" to "unavailable")
        }
        return mapOf("status" to "data", "steps" to count)
    }
}
