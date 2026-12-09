package com.notel.notel

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WatchNoteQueueTest {
    private val store = MemoryNoteStore()
    private val queue = WatchNoteQueue(store)

    @Test fun keepsConfirmedTextOfflineAndSendsOnReconnect() {
        assertTrue(queue.confirm("Headache after lunch", 123L))
        val saved = store.pending().single()
        assertEquals("Headache after lunch", saved.text)
        assertEquals(123L, saved.spokenAtMs)
        queue.sendPending(null) { _, _ -> error("No phone was reachable") }
        assertEquals(listOf(saved), store.pending())

        val reopened = WatchNoteQueue(store)
        val sent = mutableListOf<WatchNote>()
        reopened.sendPending("phone") { node, note ->
            assertEquals("phone", node)
            sent += note
            true
        }
        assertEquals(listOf(saved), sent)
        assertEquals(listOf(saved), store.pending())
        reopened.acknowledge(saved.id)
        assertTrue(store.pending().isEmpty())
    }

    @Test fun failedSendKeepsPayloadAndNextAttemptUsesSameIdsInOrder() {
        assertTrue(queue.confirm("First", 123L))
        assertTrue(queue.confirm("Second", 124L))
        val saved = store.pending()
        val attempts = mutableListOf<WatchNote>()
        queue.sendPending("phone") { _, note ->
            attempts += note
            false
        }
        assertEquals(saved.take(1), attempts)
        assertEquals(saved, store.pending())

        attempts.clear()
        queue.sendPending("phone") { _, note ->
            attempts += note
            queue.acknowledge(note.id)
            true
        }
        assertEquals(saved, attempts)
        assertTrue(store.pending().isEmpty())
    }

    private class MemoryNoteStore : WatchNoteStore {
        private val notes = linkedMapOf<String, WatchNote>()
        override fun pending() = notes.values.toList()
        override fun save(note: WatchNote): Boolean {
            notes[note.id] = note
            return true
        }
        override fun remove(id: String) {
            notes.remove(id)
        }
    }
}
