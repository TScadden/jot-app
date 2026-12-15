package com.notel.notel

internal enum class NotePostOutcome { POSTED, NOTHING_PENDING, TOKEN_INVALID, FAILED, SIGNED_OUT }

/**
 * PKG-4 (PLAN §3): the dictation queue's server drain. Signed in,
 * pending notes post straight to the server in queue order under the
 * ids they were queued with, so a retry after a lost response stores
 * nothing twice (PKG-1 idempotency on the client note id). Only ids
 * the server confirms are removed from the queue; a failure leaves
 * the queue intact for the phone drain or the next window.
 */
internal class ServerNotePoster(
    private val api: WatchServerApi,
    private val tokenStore: WatchTokenStore,
) {
    fun postAll(store: WatchNoteStore): NotePostOutcome {
        val pending = store.pending()
        if (pending.isEmpty()) return NotePostOutcome.NOTHING_PENDING
        val token = tokenStore.read() ?: return NotePostOutcome.SIGNED_OUT
        return when (val result = api.postNotes(token, pending)) {
            is ApiResult.Ok -> {
                for (id in result.value) store.remove(id)
                NotePostOutcome.POSTED
            }
            ApiResult.TokenInvalid -> {
                tokenStore.clear()
                NotePostOutcome.TOKEN_INVALID
            }
            ApiResult.Failed -> NotePostOutcome.FAILED
        }
    }
}
