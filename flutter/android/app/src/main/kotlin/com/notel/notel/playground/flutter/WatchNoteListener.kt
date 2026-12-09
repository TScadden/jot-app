package com.notel.notel.playground.flutter

import android.content.Context
import com.google.android.gms.wearable.MessageEvent
import com.google.android.gms.wearable.Wearable
import com.google.android.gms.wearable.WearableListenerService
import java.util.UUID
import org.json.JSONObject

class WatchNoteListener : WearableListenerService() {
    override fun onMessageReceived(event: MessageEvent) {
        if (event.path != "/tabs/log-note") return
        val note = runCatching {
            val json = JSONObject(event.data.decodeToString())
            val id = json.getString("id")
            require(UUID.fromString(id).toString() == id)
            require(json.getString("text").isNotBlank())
            require(json.getLong("spokenAtMs") > 0)
            id to json.toString()
        }.getOrNull() ?: return

        if (WatchNoteInbox(this).receive(note.first, note.second)) {
            Wearable.getMessageClient(this).sendMessage(
                event.sourceNodeId, "/tabs/log-note-ack", note.first.toByteArray(),
            )
        }
    }
}

internal class WatchNoteInbox(context: Context) {
    private val prefs = context.getSharedPreferences("wear_note_inbox", Context.MODE_PRIVATE)

    fun receive(id: String, json: String): Boolean = synchronized(lock) {
        // The completed marker survives redelivery after Flutter has drained the note.
        val existing = prefs.getString(id, null)
        prefs.edit().putString(id, existing ?: json).commit()
    }

    fun pending(): List<String> = synchronized(lock) {
        prefs.all.values.mapNotNull { (it as? String)?.takeUnless(String::isEmpty) }
    }

    fun complete(id: String): Boolean = synchronized(lock) {
        prefs.edit().putString(id, "").commit()
    }

    private companion object {
        val lock = Any()
    }
}
