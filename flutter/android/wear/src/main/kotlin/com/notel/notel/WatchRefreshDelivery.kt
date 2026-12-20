package com.notel.notel

import android.content.Context
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.CapabilityClient
import com.google.android.gms.wearable.Node
import com.google.android.gms.wearable.Wearable
import java.time.LocalDate
import java.time.format.DateTimeParseException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.json.JSONObject

/**
 * Watch-initiated refresh ("the watch asks the phone", DESIGN.md §2,
 * Dec 11, 2026). The watch asks the connected phone for today's data on
 * `/tabs/refresh-today`; the phone runs its capture-then-score path (or
 * answers from data under five minutes old), pushes the `/tabs/today`
 * DataItem, and acks on `/tabs/refresh-ack`. On a valid ack for today the
 * watch refreshes its server summary immediately, so the face's as-of
 * advances in the same beat as the push.
 *
 * Cadence (DESIGN §2.2): one ask on open, then every ten minutes while
 * WatchActivity is resumed (an in-process main-handler timer); a
 * fifteen-minute periodic WorkManager ask — the platform floor — for
 * ambient and doze. No new strings, permissions, wake locks, exact
 * alarms, or foreground service. A phone that is off, out of range, or
 * signed out simply never acks; the server path stays as it was.
 */

/** The ask payload `{v: 1, date, requestedAtMs}`. */
internal object WatchRefreshAsk {
    fun payload(date: LocalDate, requestedAtMs: Long): String = JSONObject()
        .put("v", 1)
        .put("date", date.toString())
        .put("requestedAtMs", requestedAtMs)
        .toString()
}

/** A parsed phone ack `{v: 1, date, ranCapture, payloadStampMs}`. */
internal data class WatchRefreshAck(
    val date: LocalDate,
    val ranCapture: Boolean,
    val payloadStampMs: Long?,
) {
    companion object {
        /** Null for anything but a v1 ack for [today]: a stale-date or
         *  malformed ack triggers nothing. `payloadStampMs` may be null
         *  (the phone's push sent nothing). */
        fun parse(raw: String, today: LocalDate): WatchRefreshAck? = try {
            val json = JSONObject(raw)
            val v = json.opt("v")
            val dateRaw = json.opt("date")
            val ranCapture = json.opt("ranCapture")
            val stamp = json.opt("payloadStampMs")
            when {
                v !is Int || v != 1 -> null
                dateRaw !is String -> null
                ranCapture !is Boolean -> null
                stamp != null && stamp != JSONObject.NULL && stamp !is Number -> null
                else -> {
                    val date = LocalDate.parse(dateRaw)
                    if (date != today) {
                        null
                    } else {
                        WatchRefreshAck(
                            date = date,
                            ranCapture = ranCapture,
                            payloadStampMs = (stamp as? Number)?.toLong(),
                        )
                    }
                }
            }
        } catch (_: org.json.JSONException) {
            null
        } catch (_: DateTimeParseException) {
            null
        }
    }
}

/**
 * Ack receipt: a valid ack for today triggers one immediate summary
 * refresh through [refresh] (production: [WatchSummaryFetcher.refresh]).
 * Returns the fetch outcome, or null when the ack was ignored — in which
 * case nothing ran and the summary store is untouched.
 */
internal class WatchRefreshAckHandler(
    private val refresh: (LocalDate) -> FetchOutcome,
    private val today: () -> LocalDate,
) {
    fun onAck(raw: String): FetchOutcome? {
        val date = today()
        val ack = WatchRefreshAck.parse(raw, date) ?: return null
        return refresh(ack.date)
    }
}

/** Sends one ask to the connected phone. Blocking: call off the main
 *  thread. Node resolution mirrors WatchNoteWorker's (the phone app's
 *  capability, nearby first). Send success means Play services accepted
 *  the message, nothing more; every failure is silent. */
internal object WatchRefreshDelivery {
    const val ASK_PATH = "/tabs/refresh-today"
    const val ACK_PATH = "/tabs/refresh-ack"
    const val IN_APP_ASK_INTERVAL_MS = 10L * 60_000L
    const val PERIODIC_ASK_MINUTES = 15L
    private const val PERIODIC_WORK_NAME = "watch_refresh_ask"
    private val askFlight = WatchPhoneAskFlight()
    private val foregroundAskExecutor = Executors.newSingleThreadExecutor()

    /** Best-effort foreground ask. It must not queue behind (or block)
     *  the Activity's server summary or pairing tasks. */
    fun requestAsk(context: Context) {
        val app = context.applicationContext
        askFlight.enqueue(foregroundAskExecutor) { deliverAsk(app) }
    }

    fun sendAsk(context: Context) {
        askFlight.runNow { deliverAsk(context.applicationContext) }
    }

    private fun deliverAsk(context: Context): Boolean = try {
        val capability = Tasks.await(
            Wearable.getCapabilityClient(context)
                .getCapability(PHONE_CAPABILITY, CapabilityClient.FILTER_REACHABLE),
            10, TimeUnit.SECONDS,
        )
        val phone = capability.nodes
            .sortedWith(compareByDescending<Node> { it.isNearby }.thenBy { it.id })
            .firstOrNull()
        if (phone == null) {
            false
        } else {
            Tasks.await(
                Wearable.getMessageClient(context).sendMessage(
                    phone.id, ASK_PATH,
                    WatchRefreshAsk.payload(LocalDate.now(), System.currentTimeMillis()).toByteArray(),
                ),
                10, TimeUnit.SECONDS,
            )
            true
        }
    } catch (_: InterruptedException) {
        Thread.currentThread().interrupt()
        false
    } catch (_: Exception) {
        false
    }

    /** The ambient/doze ask: periodic at the platform's fifteen-minute
     *  floor, its own unique name, KEEP (the WatchSummaryWorker pattern). */
    fun schedulePeriodic(context: Context) {
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            PERIODIC_WORK_NAME,
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<WatchRefreshWorker>(PERIODIC_ASK_MINUTES, TimeUnit.MINUTES).build(),
        )
    }

    /** The ack receipt the listener service runs (its callback thread
     *  is not the main thread): refresh the server summary, and poke the
     *  complication when the fetch landed. */
    fun onAckReceived(context: Context, raw: String) {
        val fetcher = WatchSummaryFetcher(
            HttpWatchServerApi(), EncryptedWatchTokenStore(context), PrefsWatchSummaryStore(context),
        ) { System.currentTimeMillis() }
        val outcome = WatchRefreshAckHandler(
            refresh = { date -> fetcher.refresh(date) },
            today = { LocalDate.now() },
        ).onAck(raw)
        if (outcome == FetchOutcome.SUCCESS) pokeScoreComplication(context)
    }
}

/** The fifteen-minute periodic ask. Never retries: a missed ask is
 *  simply the next period's ask. */
class WatchRefreshWorker(context: Context, parameters: WorkerParameters) : Worker(context, parameters) {
    override fun doWork(): Result {
        WatchRefreshDelivery.sendAsk(applicationContext)
        return Result.success()
    }
}
