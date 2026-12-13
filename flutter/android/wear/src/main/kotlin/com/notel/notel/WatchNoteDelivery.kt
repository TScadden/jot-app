package com.notel.notel

import android.content.Context
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.CapabilityClient
import com.google.android.gms.wearable.CapabilityInfo
import com.google.android.gms.wearable.MessageEvent
import com.google.android.gms.wearable.Wearable
import com.google.android.gms.wearable.WearableListenerService
import java.util.concurrent.TimeUnit
import org.json.JSONObject

private const val NOTE_PATH = "/tabs/log-note"
private const val ACK_PATH = "/tabs/log-note-ack"
// Shared with WatchRefreshDelivery: the phone app's capability is the
// phone node resolution for both watch -> phone messages.
internal const val PHONE_CAPABILITY = "tabs_watch_note_inbox"

internal class StoredWatchNotes(context: Context) : WatchNoteStore {
    val preferences = context.getSharedPreferences("watch_notes", Context.MODE_PRIVATE)

    override fun pending(): List<WatchNote> = preferences.all.values.map { raw ->
        val json = JSONObject(raw as String)
        WatchNote(json.getString("id"), json.getString("text"), json.getLong("spokenAtMs"))
    }.sortedBy { it.spokenAtMs }

    override fun save(note: WatchNote): Boolean =
        preferences.edit().putString(note.id, note.json().toString()).commit()

    override fun remove(id: String) {
        preferences.edit().remove(id).commit()
    }
}

private fun WatchNote.json() = JSONObject()
    .put("id", id)
    .put("text", text)
    .put("spokenAtMs", spokenAtMs)

class WatchNoteWorker(context: Context, parameters: WorkerParameters) : Worker(context, parameters) {
    override fun doWork(): Result {
        val store = StoredWatchNotes(applicationContext)
        if (store.preferences.all.isEmpty()) return Result.success()
        // Server first (PKG-4, PLAN §3): signed in, pending notes post
        // straight to the server in queue order and the queue drains
        // without the phone. The phone drain below is unchanged and
        // remains the path for signed-out watches, server failures,
        // and any notes the server did not confirm.
        val api = HttpWatchServerApi()
        val tokenStore = EncryptedWatchTokenStore(applicationContext)
        if (ServerNotePoster(api, tokenStore).postAll(store) == NotePostOutcome.POSTED) {
            // A posted note is a summary refresh trigger too (PLAN §3).
            val outcome = WatchSummaryFetcher(
                api, tokenStore, PrefsWatchSummaryStore(applicationContext),
            ) { System.currentTimeMillis() }.refresh(java.time.LocalDate.now())
            if (outcome == FetchOutcome.SUCCESS) pokeScoreComplication(applicationContext)
            if (store.preferences.all.isEmpty()) return Result.success()
        }
        try {
            val capability = Tasks.await(
                Wearable.getCapabilityClient(applicationContext)
                    .getCapability(PHONE_CAPABILITY, CapabilityClient.FILTER_REACHABLE),
                10, TimeUnit.SECONDS,
            )
            val phone = capability.nodes.sortedWith(compareByDescending<com.google.android.gms.wearable.Node> {
                it.isNearby
            }.thenBy { it.id }).firstOrNull()
            val client = Wearable.getMessageClient(applicationContext)
            WatchNoteQueue(store).sendPending(phone?.id) { node, note ->
                if (isStopped) return@sendPending false
                Tasks.await(
                    client.sendMessage(node, NOTE_PATH, note.json().toString().toByteArray()),
                    10, TimeUnit.SECONDS,
                )
                true
            }
        } catch (_: java.util.concurrent.ExecutionException) {
            return Result.retry()
        } catch (_: java.util.concurrent.TimeoutException) {
            return Result.retry()
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return Result.retry()
        }
        // sendMessage success only means Play services accepted the message.
        // The phone acknowledges after its inbox commit.
        return if (store.preferences.all.isEmpty()) Result.success() else Result.retry()
    }

    companion object {
        internal fun schedule(context: Context) {
            if (StoredWatchNotes(context).preferences.all.isEmpty()) return
            WorkManager.getInstance(context).enqueueUniqueWork(
                "deliver_watch_notes", ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<WatchNoteWorker>().build(),
            )
        }
    }
}

class WatchNoteEvents : WearableListenerService() {
    override fun onCapabilityChanged(capabilityInfo: CapabilityInfo) {
        if (capabilityInfo.name == PHONE_CAPABILITY && capabilityInfo.nodes.isNotEmpty()) {
            WatchNoteWorker.schedule(this)
        }
    }

    override fun onMessageReceived(messageEvent: MessageEvent) {
        if (messageEvent.path == ACK_PATH) {
            WatchNoteQueue(StoredWatchNotes(this)).acknowledge(messageEvent.data.decodeToString())
        } else if (messageEvent.path == WatchRefreshDelivery.ACK_PATH) {
            // Watch-initiated refresh: the phone answered an ask.
            WatchRefreshDelivery.onAckReceived(this, messageEvent.data.decodeToString())
        }
    }
}
