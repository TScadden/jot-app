package com.notel.notel

import android.content.Context
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * PKG-4 (signed-in watch): sign-in state. The device token lives in
 * Keystore-backed encrypted storage (Jetpack Security
 * EncryptedSharedPreferences, Dex's call per PLAN §1) and never
 * appears in logs, payloads, or diagnostics.
 */

internal interface WatchTokenStore {
    fun read(): String?
    fun write(token: String)
    fun clear()
}

internal class EncryptedWatchTokenStore(context: Context) : WatchTokenStore {
    private val preferences by lazy {
        val masterKey = MasterKey.Builder(context)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            context,
            "watch_device_token",
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
        )
    }

    override fun read(): String? = try {
        preferences.getString(KEY, null)
    } catch (_: Exception) {
        // A store that cannot be read is a signed-out watch; the
        // pairing surface is the honest rendering of that state.
        null
    }

    override fun write(token: String) {
        preferences.edit().putString(KEY, token).commit()
    }

    override fun clear() {
        preferences.edit().remove(KEY).commit()
    }

    private companion object {
        const val KEY = "device_token"
    }
}

internal sealed interface PairingBeginResult {
    data class Started(val code: String, val expiresAtMs: Long, val pollIntervalMs: Long) : PairingBeginResult
    data object Failed : PairingBeginResult
}

internal enum class PairingPollEvent { NotPairing, Pending, Approved, Denied, Expired, Failed }

/** The QR's content: the server-hosted approval page for this code. */
internal fun pairingQrContent(code: String): String =
    "https://api.jottracker.com/watch/approve?t=$code"

/** The pairing code lifetime the expiry line renders, from the server
 *  response (Juno ruling, placeholders): never hardcoded in copy. */
internal fun pairingLifetimeMinutes(startedAtMs: Long, expiresAtMs: Long): Int =
    ((expiresAtMs - startedAtMs) / 60_000L).toInt()

/**
 * The pairing state machine: start → pending → token → signed in.
 * The poll secret is held only here, for the life of one attempt;
 * an expired or denied attempt is dropped, and a fresh begin issues
 * a fresh code. The device token is delivered by the server exactly
 * once and written straight to the token store.
 */
internal class PairingController(
    private val api: WatchServerApi,
    private val tokenStore: WatchTokenStore,
    private val nowMs: () -> Long,
) {
    private var attempt: PairingStart? = null

    fun isSignedIn(): Boolean = tokenStore.read() != null

    fun beginPairing(deviceModel: String): PairingBeginResult =
        when (val result = api.startPairing(deviceModel)) {
            is ApiResult.Ok -> {
                attempt = result.value
                PairingBeginResult.Started(
                    result.value.code, result.value.expiresAtMs, result.value.pollIntervalMs,
                )
            }
            else -> PairingBeginResult.Failed
        }

    fun poll(): PairingPollEvent {
        val current = attempt ?: return PairingPollEvent.NotPairing
        if (nowMs() > current.expiresAtMs) {
            attempt = null
            return PairingPollEvent.Expired
        }
        return when (val result = api.pollPairing(current.code, current.pollSecret)) {
            is ApiResult.Ok -> when (val poll = result.value) {
                is PairingPoll.Pending -> PairingPollEvent.Pending
                is PairingPoll.Approved -> {
                    tokenStore.write(poll.deviceToken)
                    attempt = null
                    PairingPollEvent.Approved
                }
                PairingPoll.Denied -> {
                    attempt = null
                    PairingPollEvent.Denied
                }
                PairingPoll.Expired -> {
                    attempt = null
                    PairingPollEvent.Expired
                }
            }
            else -> PairingPollEvent.Failed
        }
    }

    /**
     * A 401 on the device-token surface drops the token. The signed-out
     * pairing surface is the whole rendering of this state (Juno ruling
     * §3.2: token invalid carries no string of its own).
     */
    fun onTokenInvalid() {
        tokenStore.clear()
    }
}
