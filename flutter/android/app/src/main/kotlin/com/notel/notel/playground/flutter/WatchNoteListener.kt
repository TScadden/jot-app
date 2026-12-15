package com.notel.notel.playground.flutter

import com.google.android.gms.wearable.MessageEvent
import com.google.android.gms.wearable.Wearable
import com.google.android.gms.wearable.WearableListenerService
import com.notel.notel.playground.flutter.wear_bridge.WatchNoteInbox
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
