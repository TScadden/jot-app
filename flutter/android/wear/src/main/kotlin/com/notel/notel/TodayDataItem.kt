package com.notel.notel

import com.google.android.gms.wearable.DataItem
import com.google.android.gms.wearable.DataMap
import com.google.android.gms.wearable.DataMapItem

/**
 * The one DataItem -> TodayPayload conversion, shared by the activity,
 * the complication data source, and the arrival listener, so every
 * surface reads the /tabs/today payload (v1 + v2) the same way.
 */
internal fun DataItem.toTodayPayload(): TodayPayload? {
    val data = try {
        DataMapItem.fromDataItem(this).dataMap
    } catch (_: IllegalArgumentException) {
        return null
    }
    return TodayPayload.parse(data.toPayloadFields())
}

internal fun DataMap.toPayloadFields(): Map<String, Any?> = buildMap {
    // Read optional keys only when present. DataMap primitive getters
    // otherwise return zero, which would fabricate values.
    put("v", getInt("v"))
    put("date", getString("date"))
    if (containsKey("generatedAtMs")) put("generatedAtMs", getLong("generatedAtMs"))
    if (containsKey("score")) put("score", getInt("score"))
    if (containsKey("spikes")) put("spikes", getInt("spikes"))
    if (containsKey("scoreComputedAtMs")) put("scoreComputedAtMs", getLong("scoreComputedAtMs"))
    if (containsKey("generatedUtcOffsetMinutes")) {
        put("generatedUtcOffsetMinutes", getInt("generatedUtcOffsetMinutes"))
    }
    if (containsKey("dayState")) put("dayState", getString("dayState"))
}
