package com.notel.notel.playground.flutter.health_connect_bridge

import java.time.Instant

/// Calorie windows for a day that is still in progress.
///
/// Health Connect's TotalCaloriesBurnedRecord.ENERGY_TOTAL aggregate
/// fills any part of the requested range that has no total-calorie
/// records with BMR-derived energy, and that includes the part of
/// today that hasn't happened yet. Reading [local midnight, next
/// local midnight) at 12:30 AM therefore returned a whole day's basal
/// burn (~1,600–1,700 kcal) before the user got out of bed (Dec 19,
/// 2026). Every calorie aggregate that covers today must end at "now".
object LiveDayWindow {
    /// [start, end) with the end pulled back to [now] when the window
    /// is in progress. Past windows are returned unchanged; a window
    /// that hasn't started yet collapses to an empty [start, start).
    fun capAtNow(start: Instant, end: Instant, now: Instant): Pair<Instant, Instant> = when {
        !now.isAfter(start) -> start to start
        now.isBefore(end) -> start to now
        else -> start to end
    }
}
