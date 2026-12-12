package com.notel.notel.playground.flutter

import android.content.Context
import com.google.android.gms.wearable.PutDataMapRequest
import com.google.android.gms.wearable.Wearable
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

internal class WearBridge(private val context: Context) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "com.notel.notel.playground.flutter/wear"
        private const val TODAY_PATH = "/tabs/today"
        private const val PUT_FAILED = "wear_put_today_failed"
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pendingWatchNotes" -> {
                result.success(WatchNoteInbox(context).pending())
                return
            }
            "completeWatchNote" -> {
                val id = call.arguments as? String
                result.success(id != null && WatchNoteInbox(context).complete(id))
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
            }
            Wearable.getDataClient(context).putDataItem(request.setUrgent().asPutDataRequest())
                .addOnCompleteListener { task ->
                    if (task.isSuccessful) result.success(null)
                    else result.error(PUT_FAILED, null, null)
                }
        } catch (_: Exception) {
            result.error(PUT_FAILED, null, null)
        }
    }
}
