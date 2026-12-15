package com.notel.notel.playground.flutter.wear_bridge

import android.content.Context

/// Pending watch-note inbox (moved verbatim from the app module's
/// WatchNoteListener.kt, where it lived next to the listener service).
/// It moved with the wear channel handler so [WearBridgePlugin] can
/// serve `pendingWatchNotes` / `completeWatchNote` without depending
/// on the app module; the app module's WatchNoteListener imports it
/// from here. Same SharedPreferences file ("wear_note_inbox"), same
/// key/value semantics, same process-wide lock — on-device inbox
/// state written by earlier builds is read identically. Visibility is
/// public (was `internal` in the app module) because the listener now
/// consumes it across the module boundary.
class WatchNoteInbox(context: Context) {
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
