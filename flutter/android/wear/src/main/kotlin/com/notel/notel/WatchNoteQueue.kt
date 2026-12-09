package com.notel.notel

import java.util.UUID

internal data class WatchNote(val id: String, val text: String, val spokenAtMs: Long)

internal interface WatchNoteStore {
    fun pending(): List<WatchNote>
    fun save(note: WatchNote): Boolean
    fun remove(id: String)
}

internal class WatchNoteQueue(private val store: WatchNoteStore) {
    fun confirm(text: String, spokenAtMs: Long): Boolean =
        store.save(WatchNote(UUID.randomUUID().toString(), text, spokenAtMs))

    fun sendPending(phone: String?, send: (String, WatchNote) -> Boolean) {
        if (phone == null) return
        for (note in store.pending()) {
            if (!send(phone, note)) return
        }
    }

    fun acknowledge(id: String) = store.remove(id)
}
