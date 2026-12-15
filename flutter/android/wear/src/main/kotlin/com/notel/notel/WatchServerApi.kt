package com.notel.notel

import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.time.LocalDate
import java.time.format.DateTimeParseException
import org.json.JSONArray
import org.json.JSONObject

/**
 * PKG-4 (signed-in watch): the watch's server surface, per PLAN §2 and
 * the PKG-1 contract in src/routes/watch.js. Every call is a plain
 * HTTPS request to api.jottracker.com; the device token and the poll
 * secret are credentials and are never written to logs, payloads, or
 * diagnostics anywhere in this file.
 */

internal sealed interface ApiResult<out T> {
    data class Ok<T>(val value: T) : ApiResult<T>
    data object TokenInvalid : ApiResult<Nothing>
    data object Failed : ApiResult<Nothing>
}

internal data class PairingStart(
    val code: String,
    val pollSecret: String,
    val expiresAtMs: Long,
    val pollIntervalMs: Long,
)

internal sealed interface PairingPoll {
    data class Pending(val expiresAtMs: Long) : PairingPoll
    data class Approved(val deviceToken: String) : PairingPoll
    data object Denied : PairingPoll
    data object Expired : PairingPoll
}

/**
 * One day's watch summary, mirroring GET /api/watch/summary. The score
 * ships as a value only when the server proved it from a completed
 * sync pull (PKG-1); state and dayState carry the rest.
 */
internal data class WatchSummary(
    val date: LocalDate,
    val spikes: Int?,
    val scoreValue: Int?,
    val scoreState: String,
    val scoreMissing: List<String>,
    val scoreComputedAtMs: Long?,
    val dayState: DayState,
    val serverAsOfMs: Long?,
    val generatedAtMs: Long,
) {
    fun toJson(): JSONObject {
        val score = JSONObject()
            .put("value", scoreValue ?: JSONObject.NULL)
            .put("state", scoreState)
            .put("missing", JSONArray(scoreMissing))
            .put("computedAtMs", scoreComputedAtMs ?: JSONObject.NULL)
        return JSONObject()
            .put("date", date.toString())
            .put("spikes", spikes ?: JSONObject.NULL)
            .put("score", score)
            .put("dayState", when (dayState) {
                DayState.PENDING -> "pending"
                DayState.FINAL_DATA -> "finalData"
                DayState.FINAL_NO_DATA -> "finalNoData"
            })
            .put("serverAsOfMs", serverAsOfMs ?: JSONObject.NULL)
            .put("generatedAtMs", generatedAtMs)
    }

    companion object {
        fun parse(json: JSONObject): WatchSummary? {
            val rawDate = json.optString("date").takeIf { it.isNotEmpty() } ?: return null
            val date = try {
                LocalDate.parse(rawDate)
            } catch (_: DateTimeParseException) {
                return null
            }
            val dayState = DayState.fromWire(json.optString("dayState")) ?: return null
            if (!json.has("generatedAtMs")) return null
            val score = json.optJSONObject("score") ?: return null
            val missing = mutableListOf<String>()
            score.optJSONArray("missing")?.let { array ->
                for (i in 0 until array.length()) array.optString(i).takeIf { it.isNotEmpty() }?.let(missing::add)
            }
            return WatchSummary(
                date = date,
                spikes = if (json.isNull("spikes")) null else json.optInt("spikes"),
                scoreValue = if (score.isNull("value")) null else score.optInt("value"),
                scoreState = score.optString("state"),
                scoreMissing = missing,
                scoreComputedAtMs = if (score.isNull("computedAtMs")) null else score.optLong("computedAtMs"),
                dayState = dayState,
                serverAsOfMs = if (json.isNull("serverAsOfMs")) null else json.optLong("serverAsOfMs"),
                generatedAtMs = json.optLong("generatedAtMs"),
            )
        }
    }
}

internal interface WatchServerApi {
    fun startPairing(deviceModel: String): ApiResult<PairingStart>
    fun pollPairing(code: String, pollSecret: String): ApiResult<PairingPoll>
    fun fetchSummary(token: String, date: LocalDate): ApiResult<WatchSummary>
    fun postNotes(token: String, notes: List<WatchNote>): ApiResult<List<String>>
}

internal class HttpWatchServerApi(
    private val baseUrl: String = "https://api.jottracker.com",
) : WatchServerApi {

    override fun startPairing(deviceModel: String): ApiResult<PairingStart> {
        val body = JSONObject().put("deviceModel", deviceModel)
        val response = request("POST", "/api/watch/pairing/start", body = body) ?: return ApiResult.Failed
        if (response.code != 201) return ApiResult.Failed
        val json = response.json ?: return ApiResult.Failed
        val code = json.optString("code").takeIf { it.isNotEmpty() } ?: return ApiResult.Failed
        val pollSecret = json.optString("pollSecret").takeIf { it.isNotEmpty() } ?: return ApiResult.Failed
        if (!json.has("expiresAtMs")) return ApiResult.Failed
        return ApiResult.Ok(
            PairingStart(code, pollSecret, json.optLong("expiresAtMs"), json.optLong("pollIntervalMs", 3_000L)),
        )
    }

    override fun pollPairing(code: String, pollSecret: String): ApiResult<PairingPoll> {
        val query = "code=${encode(code)}&pollSecret=${encode(pollSecret)}"
        val response = request("GET", "/api/watch/pairing/status?$query") ?: return ApiResult.Failed
        // A dead code (unknown, swept, or already delivered) polls as
        // expired: the recovery is a fresh code, the same as a timeout.
        if (response.code == 404) return ApiResult.Ok(PairingPoll.Expired)
        if (response.code != 200) return ApiResult.Failed
        val json = response.json ?: return ApiResult.Failed
        return when (json.optString("status")) {
            "pending" -> ApiResult.Ok(PairingPoll.Pending(json.optLong("expiresAtMs")))
            "approved" -> {
                val token = json.optString("deviceToken").takeIf { it.isNotEmpty() }
                    ?: return ApiResult.Failed
                ApiResult.Ok(PairingPoll.Approved(token))
            }
            "denied" -> ApiResult.Ok(PairingPoll.Denied)
            "expired" -> ApiResult.Ok(PairingPoll.Expired)
            else -> ApiResult.Failed
        }
    }

    override fun fetchSummary(token: String, date: LocalDate): ApiResult<WatchSummary> {
        val response = request("GET", "/api/watch/summary?date=$date", token = token)
            ?: return ApiResult.Failed
        if (response.code == 401) return ApiResult.TokenInvalid
        if (response.code != 200) return ApiResult.Failed
        val json = response.json ?: return ApiResult.Failed
        val summary = WatchSummary.parse(json) ?: return ApiResult.Failed
        return ApiResult.Ok(summary)
    }

    override fun postNotes(token: String, notes: List<WatchNote>): ApiResult<List<String>> {
        val array = JSONArray()
        for (note in notes) {
            array.put(
                JSONObject()
                    .put("id", note.id)
                    .put("text", note.text)
                    .put("spokenAtMs", note.spokenAtMs),
            )
        }
        val body = JSONObject().put("notes", array)
        val response = request("POST", "/api/watch/notes", token = token, body = body)
            ?: return ApiResult.Failed
        if (response.code == 401) return ApiResult.TokenInvalid
        if (response.code != 201) return ApiResult.Failed
        val json = response.json ?: return ApiResult.Failed
        val ids = json.optJSONArray("ids") ?: return ApiResult.Ok(emptyList())
        return ApiResult.Ok(List(ids.length()) { ids.optString(it) })
    }

    private data class RawResponse(val code: Int, val json: JSONObject?)

    private fun request(
        method: String,
        path: String,
        token: String? = null,
        body: JSONObject? = null,
    ): RawResponse? {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(baseUrl + path).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = 10_000
                readTimeout = 15_000
                if (token != null) setRequestProperty("Authorization", "Bearer $token")
                if (body != null) {
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json")
                    outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
                }
            }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val text = stream?.let {
                BufferedReader(InputStreamReader(it, Charsets.UTF_8)).use { reader -> reader.readText() }
            }
            RawResponse(code, text?.let { runCatching { JSONObject(it) }.getOrNull() })
        } catch (_: Exception) {
            null
        } finally {
            connection?.disconnect()
        }
    }

    private fun encode(value: String): String = URLEncoder.encode(value, "UTF-8")
}
