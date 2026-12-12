package com.notel.notel.playground.flutter

import com.google.android.gms.wearable.MessageEvent
import com.google.android.gms.wearable.WearableListenerService
import dev.fluttercommunity.workmanager.WorkManagerWrapper
import dev.fluttercommunity.workmanager.pigeon.ExistingWorkPolicy
import dev.fluttercommunity.workmanager.pigeon.OneOffTaskRequest
import java.util.UUID
import org.json.JSONObject

/**
 * Watch-initiated refresh ("the watch asks the phone", DESIGN.md §2.1,
 * Dec 11, 2026): the phone's wake path for `/tabs/refresh-today`.
 *
 * The listener does ONE thing: it enqueues an immediate one-off run of
 * the existing background machinery — the workmanager plugin's own
 * BackgroundWorker, the same dispatcher family the Daily Score periodic
 * task runs under — tagged as a watch-ask run (task name
 * `watchRefreshToday`), carrying the ask's version and date and the
 * asking node id, and returns. It never runs capture in this process and
 * never touches a store; the Dart dispatcher's `watchRefreshToday` branch
 * validates the ask and answers it.
 *
 * Enqueue binding (Dex's Step 0 verdict, BINDING-VERDICT.md, PROVEN, and
 * read firsthand against workmanager_android 0.10.9): the plugin's public
 * Kotlin API, exactly what its `registerOneOffTask` delegates to —
 * `WorkManagerWrapper.enqueueOneOffTask(OneOffTaskRequest)` →
 * `createOneOffWorkRequest` (OneTimeWorkRequest for BackgroundWorker;
 * `buildTaskInputData` stores the task name under
 * `dev.fluttercommunity.workmanager.DART_TASK` and each String input
 * under `payload_<key>`, which the worker's `decodePayload` strips before
 * handing `(task, inputData)` to the Dart callback). The callback handle
 * is the one the app's `Workmanager().initialize(...)` saved at startup.
 * AndroidX WorkManager classes are NOT referenced directly: they are not
 * on this module's compile classpath.
 */
class WatchRefreshListener : WearableListenerService() {
    override fun onMessageReceived(event: MessageEvent) {
        if (event.path != ASK_PATH) return
        val input = askInputData(event.data, event.sourceNodeId) ?: return
        runCatching {
            WorkManagerWrapper(applicationContext).enqueueOneOffTask(
                OneOffTaskRequest(
                    uniqueName = "$TASK_NAME:${UUID.randomUUID()}",
                    taskName = TASK_NAME,
                    inputData = input,
                    initialDelaySeconds = 0L,
                    existingWorkPolicy = ExistingWorkPolicy.KEEP,
                    expedited = false,
                ),
            )
        }
    }

    companion object {
        const val ASK_PATH = "/tabs/refresh-today"
        const val TASK_NAME = "watchRefreshToday"

        /**
         * The ask payload `{v, date, requestedAtMs}` mapped to the
         * binding's String input data (`version`, `date`,
         * `sourceNodeId`). An unparseable payload enqueues nothing; the
         * semantic checks (version 1, date == phone-local today) are the
         * Dart run's, so a stale ask still costs no capture.
         */
        internal fun askInputData(data: ByteArray, sourceNodeId: String?): Map<String?, Any?>? {
            if (sourceNodeId.isNullOrEmpty()) return null
            return runCatching {
                val json = JSONObject(data.decodeToString())
                mapOf<String?, Any?>(
                    "version" to json.get("v").toString(),
                    "date" to json.getString("date"),
                    "sourceNodeId" to sourceNodeId,
                )
            }.getOrNull()
        }
    }
}
