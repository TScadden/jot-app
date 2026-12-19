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
        confirmId(text, spokenAtMs) != null

    fun confirmId(text: String, spokenAtMs: Long): String? {
        val note = WatchNote(UUID.randomUUID().toString(), text, spokenAtMs)
        return note.id.takeIf { store.save(note) }
    }

    fun sendPending(phone: String?, send: (String, WatchNote) -> Boolean) {
        if (phone == null) return
        for (note in store.pending()) {
            if (!send(phone, note)) return
        }
    }

    fun acknowledge(id: String) = store.remove(id)
}
