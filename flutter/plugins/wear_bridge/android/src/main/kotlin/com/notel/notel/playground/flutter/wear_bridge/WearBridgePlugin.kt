package com.notel.notel.playground.flutter.wear_bridge

import android.content.Context
import com.google.android.gms.wearable.PutDataMapRequest
import com.google.android.gms.wearable.Wearable
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/// Wear OS companion bridge as a proper FlutterPlugin (extracted from
/// MainActivity, where it previously lived as a hand-wired
/// MethodChannel — see the former app-module `WearBridge.kt`).
///
/// Why a plugin: GeneratedPluginRegistrant registers this plugin on
/// EVERY FlutterEngine created in the app process — the main engine
/// AND the WorkManager background engine (the same mechanism that
/// registers HealthConnectBridgePlugin). The Wear V2 background push
/// calls `putToday` from the background isolate; before the
/// extraction that call hit MissingPluginException because the
/// handler existed only in MainActivity's engine. The channel name,
/// method names, argument shapes, result shapes and error codes are
/// unchanged — this is a transplant, not a rewrite. No Dart change
/// was needed.
///
/// Wear V2 schema addition: `putToday` also carries the payload's
/// optional `dayState` string ("pending" | "finalData" |
/// "finalNoData") into the DataMap when the key is present in the
/// JSON. V1 payloads omit the key and map exactly as before (absent
/// key in the DataMap, matching the existing null-key convention).
///
/// Context: the DataClient and the note inbox use the application
/// context from the plugin binding — the same context MainActivity
/// passed (`applicationContext`).
class WearBridgePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "com.notel.notel.playground.flutter/wear"
        private const val TODAY_PATH = "/tabs/today"
        private const val SUMMARY_CHANGED_PATH = "/tabs/summary-changed"
        private const val PUT_FAILED = "wear_put_today_failed"
    }

    private lateinit var applicationContext: Context
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel?.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        // Neither read the real watch inbox nor publish any data item from
        // the separate staging package, including background engines.
        if (applicationContext.packageName == "com.notel.notel.staging") {
            when (call.method) {
                "pendingWatchNotes" -> result.success(emptyList<Map<String, Any>>())
                "completeWatchNote", "sendWatchMessage" -> result.success(false)
                else -> result.error("STAGING_DISABLED", null, null)
            }
            return
        }
        when (call.method) {
            "pendingWatchNotes" -> {
                result.success(WatchNoteInbox(applicationContext).pending())
                return
            }
            "completeWatchNote" -> {
                val id = call.arguments as? String
                result.success(id != null && WatchNoteInbox(applicationContext).complete(id))
                return
            }
            "notifySummaryChanged" -> {
                // This is a receipt-only invalidation. No health metric or
                // account identifier from the phone is sent on this path.
                val date = call.argument<String>("date")
                val postedAt = call.argument<Number>("postedAtMs")?.toLong()
                if (date == null || postedAt == null || postedAt <= 0) {
                    result.error(PUT_FAILED, null, null)
                    return
                }
                try {
                    val request = PutDataMapRequest.create(SUMMARY_CHANGED_PATH)
                    request.dataMap.putString("date", date)
                    request.dataMap.putLong("postedAtMs", postedAt)
                    Wearable.getDataClient(applicationContext)
                        .putDataItem(request.setUrgent().asPutDataRequest())
                        .addOnCompleteListener { task ->
                            if (task.isSuccessful) result.success(null)
                            else result.error(PUT_FAILED, null, null)
                        }
                } catch (_: Exception) {
                    result.error(PUT_FAILED, null, null)
                }
                return
            }
            "sendWatchMessage" -> {
                sendWatchMessage(call, result)
                return
            }
        }
        if (call.method != "putToday") {
            result.notImplemented()
            return
        }

        val payloadJson = call.arguments as? String
        if (payloadJson == null) {
            result.error(PUT_FAILED, null, null)
            return
        }

        try {
            val payload = JSONObject(payloadJson)
            val request = PutDataMapRequest.create(TODAY_PATH)
            with(request.dataMap) {
                putInt("v", payload.getInt("v"))
                putString("date", payload.getString("date"))
                // The DataMap uses absent keys for null numbers. Each put replaces
                // the whole item, so a pending value clears any previous number.
                if (!payload.isNull("score")) putInt("score", payload.getInt("score"))
                if (!payload.isNull("scoreComputedAtMs")) {
                    putLong("scoreComputedAtMs", payload.getLong("scoreComputedAtMs"))
                }
                if (!payload.isNull("spikes")) putInt("spikes", payload.getInt("spikes"))
                putLong("generatedAtMs", payload.getLong("generatedAtMs"))
                if (!payload.isNull("generatedUtcOffsetMinutes")) {
                    putInt("generatedUtcOffsetMinutes", payload.getInt("generatedUtcOffsetMinutes"))
                }
                // Wear V2: dayState is a string key, present only in v2
                // payloads; absent in v1 payloads → key absent here too.
                if (!payload.isNull("dayState")) {
                    putString("dayState", payload.getString("dayState"))
                }
            }
            Wearable.getDataClient(applicationContext).putDataItem(request.setUrgent().asPutDataRequest())
                .addOnCompleteListener { task ->
                    if (task.isSuccessful) result.success(null)
                    else result.error(PUT_FAILED, null, null)
                }
        } catch (_: Exception) {
            result.error(PUT_FAILED, null, null)
        }
    }

    /// Watch-initiated refresh (Dec 11, 2026): one MessageClient send
    /// to a watch node — the ask run's ack on `/tabs/refresh-ack`.
    /// Arguments: `{nodeId, path, payload}` (payload a UTF-8 string).
    /// Result: true when Play services accepted the message (the
    /// WatchNoteDelivery fire-and-observe posture — acceptance only,
    /// not delivery), false on any failure or malformed argument.
    /// Never an error result: the Dart caller treats a failed ack
    /// as no answer, and the watch's next ask tries again.
    private fun sendWatchMessage(call: MethodCall, result: MethodChannel.Result) {
        val nodeId = call.argument<String>("nodeId")
        val path = call.argument<String>("path")
        val payload = call.argument<String>("payload")
        if (nodeId.isNullOrEmpty() || path.isNullOrEmpty() || !path.startsWith("/") ||
            payload == null
        ) {
            result.success(false)
            return
        }
        try {
            Wearable.getMessageClient(applicationContext)
                .sendMessage(nodeId, path, payload.toByteArray(Charsets.UTF_8))
                .addOnCompleteListener { task -> result.success(task.isSuccessful) }
        } catch (_: Exception) {
            result.success(false)
        }
    }
}
