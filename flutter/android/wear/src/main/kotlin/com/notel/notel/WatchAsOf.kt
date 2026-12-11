package com.notel.notel

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

/**
 * PKG-4: the ruled state lines for the server path. Every string here
 * is byte-exact from JUNO-RULING.md §3; the tests pin them.
 */

private val AsOfTime = DateTimeFormatter.ofPattern("h:mm a", Locale.US)

/**
 * Juno §3.3: the as-of line binds `serverAsOfMs` — the account's last
 * health-sync stamp for the date — never the watch's fetch time. A
 * fetch can succeed long after the phone last synced, and stamping
 * the line with the fetch time would present old data as fresh.
 */
internal fun asOfLine(serverAsOfMs: Long?, zone: ZoneId, today: LocalDate): String? {
    if (serverAsOfMs == null) return null
    val stamp = Instant.ofEpochMilli(serverAsOfMs).atZone(zone)
    val time = stamp.format(AsOfTime)
    return if (stamp.toLocalDate() == today) {
        "Data as of $time"
    } else {
        val date = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)
            .withLocale(Locale.getDefault())
            .format(stamp)
        "Data as of $date at $time"
    }
}

/** Juno §3.5: with a persisted summary, a failed fetch replaces the
 *  as-of line with this one; the persisted data stays on the face. */
internal fun refreshFailedLine(serverAsOfMs: Long?, zone: ZoneId): String? {
    if (serverAsOfMs == null) return null
    val time = Instant.ofEpochMilli(serverAsOfMs).atZone(zone).format(AsOfTime)
    return "Could not refresh. Data as of $time."
}

/** Juno §3.4: the queued-notes line. At zero there is no line: the
 *  caption clears. The line names no path, on purpose — it stays true
 *  under both the server drain and the phone drain. */
internal fun queuedNotesLine(count: Int): String? = when {
    count <= 0 -> null
    count == 1 -> "1 note waiting to send"
    else -> "$count notes waiting to send"
}

/** Juno §3.5, second surface: a signed-in watch whose first fetch
 *  fails (nothing persisted yet) shows the load-failed surface. */
internal fun shouldShowLoadFailed(
    signedIn: Boolean,
    summary: WatchSummary?,
    lastFetchFailed: Boolean,
): Boolean = signedIn && summary == null && lastFetchFailed
