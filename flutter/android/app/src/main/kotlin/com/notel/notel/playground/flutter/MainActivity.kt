package com.notel.notel.playground.flutter

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.CalendarContract
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import java.util.Locale
import androidx.core.content.ContextCompat
import androidx.activity.result.ActivityResultLauncher
import androidx.health.connect.client.contracts.ExerciseRouteRequestContract
import androidx.activity.result.contract.ActivityResultContracts
import androidx.health.connect.client.PermissionController
import com.notel.notel.playground.flutter.health_connect_bridge.HealthConnectBridgePlugin
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/// Round 12: Health Connect bridge for the connections screen (and future
/// onboarding connections step). The bridge's channel handlers now live
/// in HealthConnectBridgePlugin (local plugin package
/// plugins/health_connect_bridge) so the generated plugin registrant
/// installs them on every FlutterEngine — the main engine AND the
/// WorkManager background engine. This Activity keeps exactly one HC
/// job: owning the permission launcher (below).
///
/// NOTE: extends FlutterFragmentActivity (not FlutterActivity) because the
/// permission launcher needs ComponentActivity's ActivityResultRegistry —
/// plain FlutterActivity extends android.app.Activity, which has none.
///
/// Team-lessons applied (see ~/workspace/team/memory/LESSONS.md):
/// - Permission launcher registered in onCreate() via activityResultRegistry
///   (NOT in configureFlutterEngine — the fragment transaction timing there
///   can throw or silently never fire). The plugin never registers its
///   own launcher; it launches through the one registered here.
/// - Runtime request set = the 14 record-type reads + HISTORY, exactly like
///   the native app. READ_HEALTH_DATA_IN_BACKGROUND is never in this set.
/// - No silent failures: every error path returns a visible error code.
/// - Stuck-request guard: an in-flight request older than the timeout is
///   superseded, never stacked; Dart can also explicitly cancel.
class MainActivity : FlutterFragmentActivity() {
    private var banditVoiceAudio: BanditVoiceAudio? = null
    private val stagingHealthPermissionPrompt = StagingHealthPermissionPrompt(this)

    companion object {
        const val VOICE_CHANNEL = "com.notel.notel.playground.flutter/voice"
        // Dec 2026 speak screen: the live side of voice input. The screen
        // needs the recognizer HEADLESS — no system dialog over the Tabs
        // UI — so it drives SpeechRecognizer directly and reads partial
        // results off this event channel. The intent-based
        // startVoiceInput above stays for the plain Quick Log mic.
        const val VOICE_EVENTS_CHANNEL = "com.notel.notel.playground.flutter/voice_events"
        const val FILE_PICKER_CHANNEL = "com.notel.notel.playground.flutter/file_picker"
        const val CALENDAR_CHANNEL = "com.notel.notel.playground.flutter/calendar"
        // TAKEOVER integration (billing gate): deliberately NOT
        // playground-prefixed — the channel name is fixed by the
        // billing branch's probe (billing_play_store.dart
        // probePackageName(): MethodChannel('com.notel.notel/app_info'),
        // invokeMethod<String>('getPackageName')). The handler returns
        // this context's package name, so the SAME MainActivity answers
        // com.notel.notel.playground.flutter in the Lab build (billing
        // gate stays closed there — that is the point) and
        // com.notel.notel in the prod build.
        const val APP_INFO_CHANNEL = "com.notel.notel/app_info"
        // How many historical process exits to carry. Android keeps far
        // more; the diagnostics payload is capped at 16 KB server-side
        // and the newest few are what names a crash the user just saw.
        const val EXIT_REASON_LIMIT = 5
        // Round 48: BP CSV import cap, same as native MAX_CSV_FILE_BYTES.
        private const val MAX_CSV_FILE_BYTES = 5 * 1024 * 1024
        // Round 65: knowledge-document pick cap (see doc picker).
        private const val MAX_DOC_FILE_BYTES = 15 * 1024 * 1024
        // Labs batch import (Dec 2026): max files per multi-pick batch.
        private const val MAX_BATCH_FILES = 20
        // Runs tool (Nov 29, 2026): run-file pick cap (GPX/TCX/FIT
        // exports; the parser re-checks the same cap in Dart).
        private const val MAX_RUN_FILE_BYTES = 25 * 1024 * 1024
        // TAKEOVER Phase 4: migration-bundle pick cap. A bundle can
        // carry the extracted-knowledge store, so it gets more room
        // than a CSV; past this the export almost certainly is not
        // a migration file.
        private const val MAX_MIGRATION_FILE_BYTES = 25 * 1024 * 1024
        // TAKEOVER Phase 4 fix (Vera LOW): the migration export is
        // plaintext health data sitting in cacheDir — it must not
        // linger. Canonical export name (MigrationBundleService
        // .fileName on the Dart side); swept on every launch, and a
        // share also schedules its own deletion (see
        // scheduleMigrationExportCleanup). The delay after the
        // chooser returns gives the receiving app time to actually
        // read the file through its FileProvider URI before it
        // disappears; the launch sweep is the backstop for a
        // process that dies before the delay elapses.
        private const val MIGRATION_EXPORT_FILE_NAME = "tabs-lab-migration.json"
        private const val MIGRATION_EXPORT_CLEANUP_DELAY_MS = 60 * 1000L
        private const val REQUEST_TIMEOUT_MS = 5 * 60 * 1000L
    }

    private lateinit var permissionLauncher: ActivityResultLauncher<Set<String>>
    private lateinit var exerciseRouteLauncher: ActivityResultLauncher<String>

    // Round 19: voice-input launcher for the Quick Log mic button.
    // Registered in onCreate (same rule as the HC permission launcher —
    // never in configureFlutterEngine). Intent-based recognition needs
    // no RECORD_AUDIO permission.
    private lateinit var voiceLauncher: ActivityResultLauncher<Intent>
    private var pendingVoiceResult: MethodChannel.Result? = null

    // Dec 2026 speak screen: headless continuous recognition.
    //
    // SpeechRecognizer stops itself at every pause, so a "session" here is
    // a chain of recognizer runs: each onResults appends a segment and
    // restarts, and NO_MATCH / SPEECH_TIMEOUT restart too, so a thinking
    // pause does not end the user's entry. Only Dart ends a session
    // (stopListening / cancelListening) or an error the restart rules
    // below do not cover.
    //
    // Team lesson (silent channel failures): every path that ends a
    // session emits a visible event — "done" or "error" with a code —
    // so the screen can never sit listening to nothing.
    private var speechRecognizer: SpeechRecognizer? = null
    private var voiceEventSink: EventChannel.EventSink? = null
    private var voiceSessionActive = false
    private val voiceSegments = StringBuilder()
    private lateinit var micPermissionLauncher: ActivityResultLauncher<String>
    private var pendingMicResult: MethodChannel.Result? = null

    // Round 48: CSV file picker for the Blood Pressure import flow.
    // GetContent mirrors native BloodPressureScreen's SAF picker
    // ("*/*" so exports the system doesn't label as CSV are still
    // pickable; the Dart-side parser validates the content).
    private lateinit var csvPickerLauncher: ActivityResultLauncher<String>
    private var pendingCsvResult: MethodChannel.Result? = null

    // Round 65: document picker for Digital Knowledge Extraction.
    // A second GetContent launcher (native SettingsScreen launches
    // GetContent "*/*" for the same flow); its callback returns the
    // picked file's display name, MIME type, and base64 bytes —
    // the triple native ingestFile derives from the Uri. The CSV
    // launcher above returns decoded text only, which would
    // destroy PDFs/images before extraction.
    private lateinit var docPickerLauncher: ActivityResultLauncher<String>
    private var pendingDocResult: MethodChannel.Result? = null

    // Labs batch import (Dec 2026): multi-document picker on the same
    // file_picker channel. OpenMultipleDocuments returns every picked
    // Uri at once; per-Uri resolution clones the doc picker's (display
    // name, MIME with "application/pdf" fallback, off-thread read,
    // 15 MB MAX_DOC_FILE_BYTES cap). Registered in onCreate via
    // activityResultRegistry like every launcher here.
    private lateinit var docMultiPickerLauncher:
        ActivityResultLauncher<Array<String>>
    private var pendingDocMultiResult: MethodChannel.Result? = null

    // Runs tool (Nov 29, 2026): run-file picker for GPX/TCX
    // import. A GetContent launcher on the file_picker channel,
    // cloned from the doc picker: its callback returns the
    // picked file's display name, MIME type, and base64 bytes —
    // the CSV launcher's text-only return would destroy FIT
    // binary, and the parser is bytes-in from day one.
    private lateinit var runPickerLauncher: ActivityResultLauncher<String>
    private var pendingRunResult: MethodChannel.Result? = null

    // TAKEOVER Phase 4: migration-bundle picker for "Import from
    // Tabs Lab". A third GetContent launcher on the file_picker
    // channel; returns the picked file's TEXT (the bundle is one
    // JSON document). Registered in onCreate like every launcher.
    private lateinit var migrationPickerLauncher: ActivityResultLauncher<String>
    private var pendingMigrationResult: MethodChannel.Result? = null

    // TAKEOVER Phase 4 fix (Vera LOW): the migration SHARE chooser
    // runs through a result launcher (registered in onCreate like
    // every launcher) so its return can trigger deletion of the
    // plaintext export file it served.
    private lateinit var migrationShareLauncher: ActivityResultLauncher<Intent>
    private var pendingMigrationShareFile: java.io.File? = null

    // Round 54: calendar permission launcher for the Health Coach
    // (native CoachScreen.kt:89-113 requests READ+WRITE together at
    // first approve). Registered in onCreate like the HC launcher.
    private lateinit var calendarPermissionLauncher: ActivityResultLauncher<Array<String>>
    private var pendingCalendarResult: MethodChannel.Result? = null
    private var pendingCalendarSince: Long = 0L

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // Refresh keep-alive tap (Oct 20, 2026): this Activity is
        // singleTop, so a tap on the keep-alive notification while
        // the app is alive arrives HERE, not in onCreate. Forward
        // the date extra to the plugin (the same Activity→plugin
        // publish seam as the HC permission launcher below); Dart
        // consumes it via the plugin's takePendingScoreTap.
        setIntent(intent)
        HealthConnectBridgePlugin.publishScoreTapFromIntent(intent)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        stagingHealthPermissionPrompt.register()
        // Refresh keep-alive tap, cold-start half: a tap that
        // launched the app carries the refresh date extra on this
        // intent (see onNewIntent for the live-delivery half).
        HealthConnectBridgePlugin.publishScoreTapFromIntent(intent)
        // Vera LOW backstop: a migration export left in cacheDir by
        // a previous session (chooser never returned, process died,
        // or a build predating the cleanup) is deleted on launch —
        // plaintext health data never survives into a new session.
        try {
            java.io.File(cacheDir, MIGRATION_EXPORT_FILE_NAME).delete()
        } catch (_: Exception) {
            // Best-effort hygiene only; a failed sweep must never
            // block startup.
        }
        // Registered here in onCreate — never in configureFlutterEngine()
        // (the fragment-transaction timing there can throw or silently never
        // fire). Same semantics as Compose's rememberLauncherForActivityResult.
        permissionLauncher = activityResultRegistry.register(
            "hc_permission_launcher",
            PermissionController.createRequestPermissionResultContract()
        ) { granted: Set<String> ->
            // The pending state lives in HealthConnectBridgePlugin
            // now; the plugin instance that launched the request has
            // claimed the result route, and a delivery with no claim
            // is stale and dropped (the old pendingResult == null
            // early return).
            HealthConnectBridgePlugin.deliverPermissionResult(granted)
        }
        // Publish the registered launcher to the plugin (cleared in
        // onDestroy). Registration stays HERE, in onCreate — never in
        // configureFlutterEngine and never in the plugin (team
        // lesson: the fragment-transaction timing there can throw or
        // silently never fire).
        HealthConnectBridgePlugin.activityPermissionLauncher = permissionLauncher
        exerciseRouteLauncher = activityResultRegistry.register(
            "hc_exercise_route_launcher",
            this,
            ExerciseRouteRequestContract()
        ) { route -> HealthConnectBridgePlugin.deliverRouteResult(this, route) }
        HealthConnectBridgePlugin.activityRouteLauncher = exerciseRouteLauncher
        voiceLauncher = activityResultRegistry.register(
            "voice_input_launcher",
            ActivityResultContracts.StartActivityForResult()
        ) { result ->
            val r = pendingVoiceResult
            pendingVoiceResult = null
            if (r == null) return@register // stale (superseded)
            try {
                if (result.resultCode == RESULT_OK) {
                    val text = result.data
                        ?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                        ?.firstOrNull()
                    if (!text.isNullOrBlank()) {
                        r.success(text)
                    } else {
                        r.error("VOICE_EMPTY", "No speech was recognized", null)
                    }
                } else {
                    r.error("VOICE_CANCELLED", "Voice input cancelled", null)
                }
            } catch (_: Exception) {
                // Result already consumed — nothing to do.
            }
        }
        micPermissionLauncher = activityResultRegistry.register(
            "mic_permission_launcher",
            ActivityResultContracts.RequestPermission()
        ) { granted: Boolean ->
            val r = pendingMicResult
            pendingMicResult = null
            r?.success(granted)
        }
        csvPickerLauncher = activityResultRegistry.register(
            "csv_picker_launcher",
            ActivityResultContracts.GetContent()
        ) { uri ->
            val r = pendingCsvResult
            pendingCsvResult = null
            if (r == null) return@register // stale (superseded)
            if (uri == null) {
                // User cancelled the picker — a null success, not an
                // error (Dart treats null as "no file chosen").
                try { r.success(null) } catch (_: Exception) { }
                return@register
            }
            // Read off the main thread with the native 5 MB cap
            // (native readCsvTextCapped semantics: TooLarge / Failed
            // / Ok-with-BOM-stripped).
            Thread {
                var failureCode: String? = null
                var failureMessage: String? = null
                var text: String? = null
                try {
                    val stream = contentResolver.openInputStream(uri)
                    if (stream == null) {
                        failureCode = "READ_FAILED"
                        failureMessage = "Couldn't read this file. Please try a different CSV."
                    } else {
                        stream.use { input ->
                            val buf = ByteArray(8192)
                            var total = 0
                            val out = java.io.ByteArrayOutputStream()
                            var tooLarge = false
                            while (true) {
                                val n = input.read(buf)
                                if (n == -1) break
                                total += n
                                if (total > MAX_CSV_FILE_BYTES) {
                                    tooLarge = true
                                    break
                                }
                                out.write(buf, 0, n)
                            }
                            if (tooLarge) {
                                failureCode = "TOO_LARGE"
                                failureMessage = "This file is too large to import. The limit is 5 MB."
                            } else {
                                text = out.toString(Charsets.UTF_8.name()).removePrefix("\uFEFF")
                            }
                        }
                    }
                } catch (e: Exception) {
                    failureCode = "READ_FAILED"
                    failureMessage = "Couldn't read this file. Please try a different CSV."
                }
                runOnUiThread {
                    // Snapshot: failureCode is mutated in this (capturing)
                    // scope, so a smart cast on it cannot hold here.
                    val code = failureCode
                    try {
                        if (code != null) {
                            r.error(code, failureMessage, null)
                        } else {
                            r.success(text)
                        }
                    } catch (_: Exception) {
                        // Result already consumed — nothing to do.
                    }
                }
            }.start()
        }
        docPickerLauncher = activityResultRegistry.register(
            "doc_picker_launcher",
            ActivityResultContracts.GetContent()
        ) { uri ->
            val r = pendingDocResult
            pendingDocResult = null
            if (r == null) return@register // stale (superseded)
            if (uri == null) {
                // User cancelled — a null success, not an error.
                try { r.success(null) } catch (_: Exception) { }
                return@register
            }
            // Resolve name/MIME exactly like native ingestFile:
            // display name from the content resolver, MIME from
            // getType with the same "application/pdf" fallback.
            val mimeType = contentResolver.getType(uri) ?: "application/pdf"
            var displayName = "unknown_file"
            try {
                contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                    val idx = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0 && cursor.moveToFirst()) {
                        displayName = cursor.getString(idx) ?: displayName
                    }
                }
            } catch (_: Exception) { }
            // Read off the main thread with a 15 MB cap (Gemini's
            // inline-data requests are the real ceiling; a file
            // past this cap could never be extracted, so failing
            // visibly here beats a doomed upload).
            Thread {
                var failureCode: String? = null
                var failureMessage: String? = null
                var base64: String? = null
                try {
                    val stream = contentResolver.openInputStream(uri)
                    if (stream == null) {
                        failureCode = "READ_FAILED"
                        failureMessage = "Couldn't read this file. Please try a different file."
                    } else {
                        stream.use { input ->
                            val buf = ByteArray(8192)
                            var total = 0
                            val out = java.io.ByteArrayOutputStream()
                            var tooLarge = false
                            while (true) {
                                val n = input.read(buf)
                                if (n == -1) break
                                total += n
                                if (total > MAX_DOC_FILE_BYTES) {
                                    tooLarge = true
                                    break
                                }
                                out.write(buf, 0, n)
                            }
                            if (tooLarge) {
                                failureCode = "TOO_LARGE"
                                failureMessage = "This file is too large to add. The limit is 15 MB."
                            } else {
                                base64 = android.util.Base64.encodeToString(
                                    out.toByteArray(), android.util.Base64.NO_WRAP)
                            }
                        }
                    }
                } catch (e: Exception) {
                    failureCode = "READ_FAILED"
                    failureMessage = "Couldn't read this file. Please try a different file."
                }
                val nameSnapshot = displayName
                runOnUiThread {
                    val code = failureCode
                    val b64 = base64
                    try {
                        if (code != null) {
                            r.error(code, failureMessage, null)
                        } else if (b64 == null) {
                            r.error("READ_FAILED",
                                "Couldn't read this file. Please try a different file.", null)
                        } else {
                            r.success(mapOf(
                                "name" to nameSnapshot,
                                "mimeType" to mimeType,
                                "base64Data" to b64
                            ))
                        }
                    } catch (_: Exception) {
                        // Result already consumed — nothing to do.
                    }
                }
            }.start()
        }
        docMultiPickerLauncher = activityResultRegistry.register(
            "doc_multi_picker_launcher",
            ActivityResultContracts.OpenMultipleDocuments()
        ) { uris ->
            val r = pendingDocMultiResult
            pendingDocMultiResult = null
            if (r == null) return@register // stale (superseded)
            if (uris.isEmpty()) {
                // User cancelled the picker — a null success, not an
                // error (Dart treats null as "no files chosen").
                try { r.success(null) } catch (_: Exception) { }
                return@register
            }
            // Resolve name/MIME per Uri exactly like the single doc
            // picker: display name from the content resolver, MIME
            // from getType with the same "application/pdf" fallback.
            data class PickedUri(
                val uri: android.net.Uri,
                val name: String,
                val mimeType: String
            )
            val picked = uris.map { uri ->
                val mimeType = contentResolver.getType(uri) ?: "application/pdf"
                var displayName = "unknown_file"
                try {
                    contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                        val idx = cursor.getColumnIndex(
                            android.provider.OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0 && cursor.moveToFirst()) {
                            displayName = cursor.getString(idx) ?: displayName
                        }
                    }
                } catch (_: Exception) { }
                PickedUri(uri, displayName, mimeType)
            }
            // Read off the main thread with the same 15 MB cap, one
            // file at a time. Every file yields exactly one entry:
            // {name, mimeType, base64Data} on success or
            // {name, errorCode} on failure — a failed file never
            // fails the batch. Files past the batch cap of 20 are
            // not read at all; they come back as BATCH_LIMIT entries
            // so the Dart side can give each one an explained row.
            Thread {
                val entries = mutableListOf<Map<String, String>>()
                for ((index, p) in picked.withIndex()) {
                    if (index >= MAX_BATCH_FILES) {
                        entries.add(mapOf(
                            "name" to p.name,
                            "errorCode" to "BATCH_LIMIT"
                        ))
                        continue
                    }
                    var failureCode: String? = null
                    var base64: String? = null
                    try {
                        val stream = contentResolver.openInputStream(p.uri)
                        if (stream == null) {
                            failureCode = "READ_FAILED"
                        } else {
                            stream.use { input ->
                                val buf = ByteArray(8192)
                                var total = 0
                                val out = java.io.ByteArrayOutputStream()
                                var tooLarge = false
                                while (true) {
                                    val n = input.read(buf)
                                    if (n == -1) break
                                    total += n
                                    if (total > MAX_DOC_FILE_BYTES) {
                                        tooLarge = true
                                        break
                                    }
                                    out.write(buf, 0, n)
                                }
                                if (tooLarge) {
                                    failureCode = "TOO_LARGE"
                                } else {
                                    base64 = android.util.Base64.encodeToString(
                                        out.toByteArray(),
                                        android.util.Base64.NO_WRAP)
                                }
                            }
                        }
                    } catch (e: Exception) {
                        failureCode = "READ_FAILED"
                    }
                    val code = failureCode
                    val b64 = base64
                    if (code != null) {
                        entries.add(mapOf(
                            "name" to p.name,
                            "errorCode" to code
                        ))
                    } else if (b64 == null) {
                        entries.add(mapOf(
                            "name" to p.name,
                            "errorCode" to "READ_FAILED"
                        ))
                    } else {
                        entries.add(mapOf(
                            "name" to p.name,
                            "mimeType" to p.mimeType,
                            "base64Data" to b64
                        ))
                    }
                }
                runOnUiThread {
                    try {
                        r.success(entries)
                    } catch (_: Exception) {
                        // Result already consumed — nothing to do.
                    }
                }
            }.start()
        }
        runPickerLauncher = activityResultRegistry.register(
            "run_picker_launcher",
            ActivityResultContracts.GetContent()
        ) { uri ->
            val r = pendingRunResult
            pendingRunResult = null
            if (r == null) return@register // stale (superseded)
            if (uri == null) {
                // User cancelled — a null success, not an error.
                try { r.success(null) } catch (_: Exception) { }
                return@register
            }
            // Display name + MIME exactly like the doc picker.
            val mimeType = contentResolver.getType(uri) ?: "application/octet-stream"
            var displayName = "unknown_file"
            try {
                contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                    val idx = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0 && cursor.moveToFirst()) {
                        displayName = cursor.getString(idx) ?: displayName
                    }
                }
            } catch (_: Exception) { }
            // Read off the main thread with the 25 MB run-file cap.
            Thread {
                var failureCode: String? = null
                var failureMessage: String? = null
                var base64: String? = null
                try {
                    val stream = contentResolver.openInputStream(uri)
                    if (stream == null) {
                        failureCode = "READ_FAILED"
                        failureMessage = "Couldn't read this file. Please try a different file."
                    } else {
                        stream.use { input ->
                            val buf = ByteArray(8192)
                            var total = 0
                            val out = java.io.ByteArrayOutputStream()
                            var tooLarge = false
                            while (true) {
                                val n = input.read(buf)
                                if (n == -1) break
                                total += n
                                if (total > MAX_RUN_FILE_BYTES) {
                                    tooLarge = true
                                    break
                                }
                                out.write(buf, 0, n)
                            }
                            if (tooLarge) {
                                failureCode = "TOO_LARGE"
                                failureMessage = "This file is too large to import. The limit is 25 MB."
                            } else {
                                base64 = android.util.Base64.encodeToString(
                                    out.toByteArray(), android.util.Base64.NO_WRAP)
                            }
                        }
                    }
                } catch (e: Exception) {
                    failureCode = "READ_FAILED"
                    failureMessage = "Couldn't read this file. Please try a different file."
                }
                val nameSnapshot = displayName
                runOnUiThread {
                    val code = failureCode
                    val b64 = base64
                    try {
                        if (code != null) {
                            r.error(code, failureMessage, null)
                        } else if (b64 == null) {
                            r.error("READ_FAILED",
                                "Couldn't read this file. Please try a different file.", null)
                        } else {
                            r.success(mapOf(
                                "name" to nameSnapshot,
                                "mimeType" to mimeType,
                                "base64Data" to b64
                            ))
                        }
                    } catch (_: Exception) {
                        // Result already consumed — nothing to do.
                    }
                }
            }.start()
        }
        migrationPickerLauncher = activityResultRegistry.register(
            "migration_picker_launcher",
            ActivityResultContracts.GetContent()
        ) { uri ->
            val r = pendingMigrationResult
            pendingMigrationResult = null
            if (r == null) return@register // stale (superseded)
            if (uri == null) {
                // User cancelled the picker — a null success, not an
                // error (Dart treats null as "no file chosen").
                try { r.success(null) } catch (_: Exception) { }
                return@register
            }
            // Read off the main thread with the migration cap
            // (CSV-picker semantics: TooLarge / Failed / Ok with
            // the BOM stripped).
            Thread {
                var failureCode: String? = null
                var failureMessage: String? = null
                var text: String? = null
                try {
                    val stream = contentResolver.openInputStream(uri)
                    if (stream == null) {
                        failureCode = "READ_FAILED"
                        failureMessage = "Couldn't read this file. Please try a different file."
                    } else {
                        stream.use { input ->
                            val buf = ByteArray(8192)
                            var total = 0
                            val out = java.io.ByteArrayOutputStream()
                            var tooLarge = false
                            while (true) {
                                val n = input.read(buf)
                                if (n == -1) break
                                total += n
                                if (total > MAX_MIGRATION_FILE_BYTES) {
                                    tooLarge = true
                                    break
                                }
                                out.write(buf, 0, n)
                            }
                            if (tooLarge) {
                                failureCode = "TOO_LARGE"
                                failureMessage = "This file is too large to import. The limit is 25 MB."
                            } else {
                                text = out.toString(Charsets.UTF_8.name()).removePrefix("\uFEFF")
                            }
                        }
                    }
                } catch (e: Exception) {
                    failureCode = "READ_FAILED"
                    failureMessage = "Couldn't read this file. Please try a different file."
                }
                runOnUiThread {
                    val code = failureCode
                    try {
                        if (code != null) {
                            r.error(code, failureMessage, null)
                        } else {
                            r.success(text)
                        }
                    } catch (_: Exception) {
                        // Result already consumed — nothing to do.
                    }
                }
            }.start()
        }
        migrationShareLauncher = activityResultRegistry.register(
            "migration_share_launcher",
            ActivityResultContracts.StartActivityForResult()
        ) { _ ->
            // The share chooser has returned: schedule deletion of
            // the plaintext export file (Vera LOW). The result code
            // is meaningless for a chooser — cleanup happens either
            // way, sent or cancelled.
            val file = pendingMigrationShareFile
            pendingMigrationShareFile = null
            if (file != null) scheduleMigrationExportCleanup(file)
        }
        calendarPermissionLauncher = activityResultRegistry.register(
            "calendar_permission_launcher",
            ActivityResultContracts.RequestMultiplePermissions()
        ) { _ ->
            val r = pendingCalendarResult
            pendingCalendarResult = null
            if (r == null) return@register // stale (timed out / cancelled / superseded)
            try {
                r.success(calendarPermissionStatusMap())
            } catch (_: Exception) {
                // Result already consumed — nothing to do.
            }
        }
    }

    override fun onPostResume() {
        super.onPostResume()
        stagingHealthPermissionPrompt.deliverIfResumed()
    }

    override fun onStop() {
        stagingHealthPermissionPrompt.onStop()
        banditVoiceAudio?.stopForBackground()
        super.onStop()
    }

    override fun onDestroy() {
        stagingHealthPermissionPrompt.destroy()
        banditVoiceAudio?.stop()
        banditVoiceAudio = null
        // Dec 2026 speak screen: never leave the microphone open behind a
        // dead Activity.
        endVoiceSession(emitDone = false)
        voiceEventSink = null
        // Unpublish the HC permission launcher so a background engine
        // in this process can never launch through a dead Activity's
        // launcher — it gets the plugin's NO_LAUNCHER error instead.
        if (HealthConnectBridgePlugin.activityPermissionLauncher === permissionLauncher) {
            HealthConnectBridgePlugin.activityPermissionLauncher = null
        }
        if (::exerciseRouteLauncher.isInitialized &&
            HealthConnectBridgePlugin.activityRouteLauncher === exerciseRouteLauncher
        ) {
            HealthConnectBridgePlugin.activityRouteLauncher = null
        }
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        stagingHealthPermissionPrompt.install(flutterEngine.dartExecutor.binaryMessenger)
        banditVoiceAudio = BanditVoiceAudio(this).also {
            it.install(flutterEngine.dartExecutor.binaryMessenger)
        }
        // The wear channel (com.notel.notel.playground.flutter/wear)
        // is NOT wired here: it is registered by WearBridgePlugin, a
        // local FlutterPlugin (plugins/wear_bridge), so the generated
        // registrant installs it on every engine — including the
        // WorkManager background engine, where this Activity's
        // handlers never existed and the Wear V2 background push's
        // putToday call failed with MissingPluginException.
        // The Health Connect channel (HC_CHANNEL) is NOT wired here:
        // it is registered by HealthConnectBridgePlugin, a local
        // FlutterPlugin, so the generated registrant installs it on
        // every engine — including the WorkManager background engine,
        // where this Activity's handlers never existed. The Activity
        // still owns the HC permission launcher (see onCreate).
        installRunShareImageChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            applicationContext
        )
        // Round 19: voice input for the Quick Log mic button.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, VOICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startVoiceInput" -> startVoiceInput(result)
                    // Dec 2026 speak screen (headless recognition).
                    "hasMicPermission" -> result.success(hasMicPermission())
                    "requestMicPermission" -> requestMicPermission(result)
                    "isRecognitionAvailable" ->
                        result.success(SpeechRecognizer.isRecognitionAvailable(this))
                    "startListening" -> startListeningSession(result)
                    "stopListening" -> stopListeningSession(result)
                    "cancelListening" -> cancelListeningSession(result)
                    else -> result.notImplemented()
                }
            }
        // Dec 2026 speak screen: partial results, segments and errors.
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, VOICE_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    voiceEventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    // The screen went away. Never leave the mic open.
                    endVoiceSession(emitDone = false)
                    voiceEventSink = null
                }
            })
        // Round 48: SAF text-file picker for the Blood Pressure CSV
        // import (native BloodPressureScreen launches "*/*" too).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILE_PICKER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickCsvText" -> pickCsvText(result)
                    // Round 65: knowledge-document pick (name/MIME/
                    // base64) for Digital Knowledge Extraction.
                    "pickDocumentFile" -> pickDocumentFile(result)
                    // Labs batch import (Dec 2026): multi-document
                    // pick (per-file name/MIME/base64 entries) for
                    // the Labs batch import flow.
                    "pickDocumentFiles" -> pickDocumentFiles(result)
                    // Runs tool (Nov 29, 2026): run-file pick
                    // (name/MIME/base64) for GPX/TCX import.
                    "pickRunFile" -> pickRunFile(result)
                    // TAKEOVER Phase 4: migration-bundle pick + share
                    // (Lab export → production import).
                    "pickMigrationText" -> pickMigrationText(result)
                    "shareMigrationFile" -> shareMigrationFile(
                        call.argument<String>("fileName"),
                        call.argument<String>("content"),
                        result
                    )
                    else -> result.notImplemented()
                }
            }
        // Round 54: device calendar bridge for the Health Coach
        // (native CoachViewModel calendar paths, ported below).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CALENDAR_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (packageName == "com.notel.notel.staging") {
                    if (call.method == "getPermissionStatus") {
                        result.success(mapOf("read" to false, "write" to false))
                    } else {
                        result.error("STAGING_DISABLED", "Calendar access is disabled in Tabs Staging.", null)
                    }
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "getPermissionStatus" -> result.success(calendarPermissionStatusMap())
                    "requestPermissions" -> requestCalendarPermissions(result)
                    "cancelRequest" -> cancelPendingCalendarRequest(result)
                    "listWritableCalendars" -> listWritableCalendars(result)
                    "insertEvent" -> insertCalendarEvent(
                        call.argument<String>("title"),
                        call.argument<String>("date"),
                        call.argument<String>("time"),
                        call.argument<String>("description"),
                        call.argument<String>("connectedEmail"),
                        result
                    )
                    "deleteEvents" -> deleteCalendarEvents(
                        call.argument<String>("title"),
                        call.argument<String>("date"),
                        result
                    )
                    "getUpcomingEvents" -> getUpcomingCalendarEvents(result)
                    "queryEventsInRange" -> queryCalendarEventsInRange(
                        result,
                        call.argument<String>("title"),
                        call.argument<String>("calendarName"),
                        (call.argument<Number>("startMs") ?: 0L).toLong(),
                        (call.argument<Number>("endMs") ?: 0L).toLong()
                    )
                    else -> result.notImplemented()
                }
            }
        // TAKEOVER integration (billing gate): package-name probe for
        // the billing branch's BillingEnvironment. Contract (matches
        // billing_play_store.dart probePackageName exactly):
        //   channel: com.notel.notel/app_info
        //   method:  getPackageName  (no arguments)
        //   returns: String — this context's package name
        // The billing gate is an AND: this answer must equal
        // com.notel.notel AND the build must carry
        // --dart-define=TABS_PRODUCTION_BILLING=true (prod CI only).
        // In the Lab this returns the Lab package name, so the gate
        // stays closed. Error path returns a visible code — never a
        // silent null that could be misread (team lesson).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_INFO_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPackageName" -> {
                        try {
                            result.success(packageName)
                        } catch (e: Exception) {
                            result.error("PACKAGE_NAME_FAILED", e.message, null)
                        }
                    }
                    // Crash breadcrumb, Dec 31 2026: a process the system
                    // kills throws nothing, so Dart's own breadcrumb can
                    // only say "this run never said goodbye" and never WHY.
                    // Android itself keeps the answer — ActivityManager's
                    // historical exit reasons name a low-memory kill, a
                    // native crash, an ANR or a plain user stop. Codes,
                    // counters and times only: the system's `description`
                    // string is free text and is never read, so nothing
                    // here can carry health data.
                    "getExitReasons" -> {
                        try {
                            result.success(recentExitReasons())
                        } catch (e: Exception) {
                            result.error("EXIT_REASONS_FAILED", e.javaClass.simpleName, null)
                        }
                    }
                    "setKeepScreenOn" -> {
                        val on = call.argument<Boolean>("on") == true
                        if (on) {
                            window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /// The most recent process exits Android recorded for this app,
    /// newest first, at most [EXIT_REASON_LIMIT]. Empty below API 30,
    /// where the system keeps no such history.
    ///
    /// Reason and importance are the platform's own integer codes
    /// (ApplicationExitInfo.REASON_* / RunningAppProcessInfo.IMPORTANCE_*),
    /// `pssKb`/`rssKb` are the memory the process held when it went, and
    /// `atMs` is wall-clock. The system's human-readable `description` is
    /// deliberately NOT read: it is free text that could quote anything
    /// the process was doing, and the codes already say what died.
    private fun recentExitReasons(): List<Map<String, Any?>> {
        if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.R) {
            return emptyList()
        }
        val am = getSystemService(android.content.Context.ACTIVITY_SERVICE)
            as? android.app.ActivityManager ?: return emptyList()
        val exits = am.getHistoricalProcessExitReasons(
            packageName, 0, EXIT_REASON_LIMIT,
        )
        return exits.map { info ->
            mapOf(
                "reason" to info.reason,
                "status" to info.status,
                "importance" to info.importance,
                "pssKb" to info.pss,
                "rssKb" to info.rss,
                "atMs" to info.timestamp,
            )
        }
    }

    /// Round 48: launches the system file picker and returns the
    /// picked file's text to Dart (null when the user cancels).
    /// Every failure path returns a visible error code — never a
    /// silent no-op.
    /// Round 65: launches the system document picker for Digital
    /// Knowledge Extraction. Every failure path returns a visible
    /// error code — never a silent no-op.
    private fun pickDocumentFile(result: MethodChannel.Result) {
        if (pendingDocResult != null) {
            result.error("IN_FLIGHT", "A file pick is already in progress", null)
            return
        }
        if (!::docPickerLauncher.isInitialized) {
            result.error("UNAVAILABLE", "Couldn't open the file picker.", null)
            return
        }
        pendingDocResult = result
        try {
            docPickerLauncher.launch("*/*")
        } catch (e: Exception) {
            pendingDocResult = null
            result.error("LAUNCH_FAILED", "Couldn't open the file picker.", null)
        }
    }

    /// Labs batch import (Dec 2026): launches the system
    /// multi-document picker for the Labs batch import flow. Same
    /// IN_FLIGHT / UNAVAILABLE / LAUNCH_FAILED discipline as
    /// [pickDocumentFile]; per-file failures come back as per-file
    /// entries, never as a whole-pick error.
    private fun pickDocumentFiles(result: MethodChannel.Result) {
        if (pendingDocMultiResult != null) {
            result.error("IN_FLIGHT", "A file pick is already in progress", null)
            return
        }
        if (!::docMultiPickerLauncher.isInitialized) {
            result.error("UNAVAILABLE", "Couldn't open the file picker.", null)
            return
        }
        pendingDocMultiResult = result
        try {
            docMultiPickerLauncher.launch(arrayOf("*/*"))
        } catch (e: Exception) {
            pendingDocMultiResult = null
            result.error("LAUNCH_FAILED", "Couldn't open the file picker.", null)
        }
    }

    /// Runs tool (Nov 29, 2026): launches the system run-file
    /// picker for GPX/TCX import. Every failure path returns a
    /// visible error code — never a silent no-op.
    private fun pickRunFile(result: MethodChannel.Result) {
        if (pendingRunResult != null) {
            result.error("IN_FLIGHT", "A file pick is already in progress", null)
            return
        }
        if (!::runPickerLauncher.isInitialized) {
            result.error("UNAVAILABLE", "Couldn't open the file picker.", null)
            return
        }
        pendingRunResult = result
        try {
            runPickerLauncher.launch("*/*")
        } catch (e: Exception) {
            pendingRunResult = null
            result.error("LAUNCH_FAILED", "Couldn't open the file picker.", null)
        }
    }

    /// TAKEOVER Phase 4: launches the system file picker and returns
    /// the picked migration bundle's text to Dart (null when the user
    /// cancels). Every failure path returns a visible error code —
    /// never a silent no-op.
    private fun pickMigrationText(result: MethodChannel.Result) {
        if (pendingMigrationResult != null) {
            result.error("IN_FLIGHT", "A file pick is already in progress", null)
            return
        }
        if (!::migrationPickerLauncher.isInitialized) {
            result.error("UNAVAILABLE", "Couldn't open the file picker.", null)
            return
        }
        pendingMigrationResult = result
        try {
            migrationPickerLauncher.launch("*/*")
        } catch (e: Exception) {
            pendingMigrationResult = null
            result.error("LAUNCH_FAILED", "Couldn't open the file picker.", null)
        }
    }

    /// TAKEOVER Phase 4: export hand-off for the migration bundle —
    /// the Round 48 CSV pattern (cache-dir file + FileProvider URI +
    /// ACTION_SEND chooser), with two deliberate differences: the
    /// MIME type is application/json, and there is NO MediaStore
    /// copy to Downloads. The bundle carries health data; the share
    /// sheet is the delivery, not a second plaintext copy left on
    /// shared storage. Success = the chooser was launched.
    private fun shareMigrationFile(fileName: String?, content: String?, result: MethodChannel.Result) {
        try {
            val name = fileName?.takeIf { it.isNotBlank() } ?: MIGRATION_EXPORT_FILE_NAME
            val bytes = (content ?: "").toByteArray(Charsets.UTF_8)
            val cacheFile = java.io.File(cacheDir, name)
            cacheFile.writeBytes(bytes)
            val shareUri = androidx.core.content.FileProvider.getUriForFile(
                this, "$packageName.provider", cacheFile
            )
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "application/json"
                putExtra(Intent.EXTRA_STREAM, shareUri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(intent, "Share Tabs data")
            if (::migrationShareLauncher.isInitialized) {
                // Chooser via the result launcher: its return
                // schedules the export file's deletion (Vera LOW).
                pendingMigrationShareFile = cacheFile
                migrationShareLauncher.launch(chooser)
            } else {
                // Launcher missing (should not happen — it is
                // registered in onCreate): still share, and still
                // schedule the cleanup directly.
                startActivity(chooser)
                scheduleMigrationExportCleanup(cacheFile)
            }
            result.success(true)
        } catch (_: Exception) {
            pendingMigrationShareFile = null
            result.error("SHARE_FAILED", "Could not share the export file.", null)
        }
    }

    /// Schedules deletion of a shared migration export file after
    /// a grace delay (the receiving app reads it through the
    /// FileProvider URI once the chooser returns; deleting in the
    /// same instant could race that read). Only deletes when the
    /// file is still the exact write that was shared — a newer
    /// export under the same name (newer mtime) is left for its
    /// own cleanup / the next-launch sweep. Never throws.
    private fun scheduleMigrationExportCleanup(file: java.io.File) {
        try {
            val sharedModified = file.lastModified()
            Handler(Looper.getMainLooper()).postDelayed({
                try {
                    if (file.lastModified() == sharedModified) file.delete()
                } catch (_: Exception) {
                }
            }, MIGRATION_EXPORT_CLEANUP_DELAY_MS)
        } catch (_: Exception) {
            // The next-launch sweep in onCreate is the backstop.
        }
    }

    private fun pickCsvText(result: MethodChannel.Result) {
        if (pendingCsvResult != null) {
            result.error("IN_FLIGHT", "A file pick is already in progress", null)
            return
        }
        pendingCsvResult = result
        try {
            csvPickerLauncher.launch("*/*")
        } catch (e: Exception) {
            pendingCsvResult = null
            result.error("LAUNCH_FAILED", "Couldn't open the file picker.", null)
        }
    }

    /// Round 19: launches the system speech recognizer and returns the top
    /// result to Dart. Every failure path returns a visible error code —
    /// never a silent no-op (team lesson: silent channel failures).

    // ── Dec 2026 speak screen: headless continuous recognition ───────────
    //
    // The Tabs speak screen owns the UI, so nothing here shows a dialog:
    // SpeechRecognizer is driven directly and its partial results stream
    // to Dart over VOICE_EVENTS_CHANNEL. That needs RECORD_AUDIO, which
    // the intent-based startVoiceInput above does not.

    private fun hasMicPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun requestMicPermission(result: MethodChannel.Result) {
        if (hasMicPermission()) {
            result.success(true)
            return
        }
        val pending = pendingMicResult
        if (pending != null) {
            result.error("IN_FLIGHT", "A microphone permission request is already in progress.", null)
            return
        }
        if (!::micPermissionLauncher.isInitialized) {
            result.error("NO_LAUNCHER", "Permission launcher is not registered.", null)
            return
        }
        pendingMicResult = result
        try {
            micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
        } catch (e: Exception) {
            pendingMicResult = null
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    private fun emitVoiceEvent(event: Map<String, Any?>) {
        // Recognizer callbacks already arrive on the main thread, but the
        // restart path can be reached from a posted runnable — the sink
        // must only ever be touched there.
        if (Looper.myLooper() == Looper.getMainLooper()) {
            voiceEventSink?.success(event)
        } else {
            Handler(Looper.getMainLooper()).post { voiceEventSink?.success(event) }
        }
    }

    /// The text recognized so far: the finished segments plus whatever the
    /// current run has heard. The screen shows exactly this.
    private fun voiceTranscript(partial: String): String {
        val finished = voiceSegments.toString().trim()
        val live = partial.trim()
        return when {
            finished.isEmpty() -> live
            live.isEmpty() -> finished
            else -> "$finished $live"
        }
    }

    private fun startListeningSession(result: MethodChannel.Result) {
        if (!hasMicPermission()) {
            result.error("NO_MIC_PERMISSION", "Microphone permission is not granted.", null)
            return
        }
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            result.error("NO_RECOGNIZER", "Speech recognition is not available on this device.", null)
            return
        }
        if (voiceSessionActive) {
            result.error("IN_FLIGHT", "A listening session is already in progress.", null)
            return
        }
        voiceSegments.setLength(0)
        voiceSessionActive = true
        try {
            initSpeechRecognizer()
            startRecognizerRun()
            result.success(null)
        } catch (e: Exception) {
            voiceSessionActive = false
            destroySpeechRecognizer()
            result.error("START_FAILED", e.message ?: "Could not start listening.", null)
        }
    }

    private fun stopListeningSession(result: MethodChannel.Result) {
        if (!voiceSessionActive) {
            // Already stopped — report the transcript rather than an error,
            // so a double tap on Stop cannot lose the user's words.
            result.success(voiceTranscript(""))
            return
        }
        // Clear the flag FIRST: the listener's restart rules read it, and
        // the stop below lands as onResults or onError.
        voiceSessionActive = false
        try {
            speechRecognizer?.stopListening()
        } catch (_: Exception) {
        }
        val transcript = voiceTranscript("")
        destroySpeechRecognizer()
        emitVoiceEvent(mapOf("type" to "done", "text" to transcript))
        result.success(transcript)
    }

    private fun cancelListeningSession(result: MethodChannel.Result) {
        endVoiceSession(emitDone = false)
        result.success(null)
    }

    private fun endVoiceSession(emitDone: Boolean) {
        val wasActive = voiceSessionActive
        voiceSessionActive = false
        try {
            speechRecognizer?.cancel()
        } catch (_: Exception) {
        }
        destroySpeechRecognizer()
        if (emitDone && wasActive) {
            emitVoiceEvent(mapOf("type" to "done", "text" to voiceTranscript("")))
        }
        voiceSegments.setLength(0)
    }

    private fun initSpeechRecognizer() {
        if (speechRecognizer != null) return
        speechRecognizer = SpeechRecognizer.createSpeechRecognizer(this).apply {
            setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {
                    emitVoiceEvent(mapOf("type" to "ready"))
                }

                override fun onBeginningOfSpeech() {}

                override fun onRmsChanged(rmsdB: Float) {
                    // Drives the sparkle's breathing on the speak screen.
                    emitVoiceEvent(mapOf("type" to "rms", "db" to rmsdB.toDouble()))
                }

                override fun onBufferReceived(buffer: ByteArray?) {}

                override fun onEndOfSpeech() {}

                override fun onError(error: Int) {
                    if (!voiceSessionActive) return // stopped or cancelled by Dart
                    // A pause is not the end of an entry: the recognizer
                    // reports silence as NO_MATCH or SPEECH_TIMEOUT, and the
                    // native VoiceLogActivity's rule is to start it again.
                    if (error == SpeechRecognizer.ERROR_NO_MATCH ||
                        error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT
                    ) {
                        restartRecognizerRun()
                        return
                    }
                    if (error == SpeechRecognizer.ERROR_CLIENT) return
                    voiceSessionActive = false
                    emitVoiceEvent(
                        mapOf(
                            "type" to "error",
                            "code" to voiceErrorCode(error),
                            "message" to voiceErrorMessage(error),
                            "text" to voiceTranscript(""),
                        )
                    )
                    destroySpeechRecognizer()
                }

                override fun onResults(results: Bundle?) {
                    val match = results
                        ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?.firstOrNull()
                        ?.trim()
                    if (!match.isNullOrEmpty()) {
                        if (voiceSegments.isNotEmpty()) voiceSegments.append(' ')
                        voiceSegments.append(match)
                    }
                    if (!voiceSessionActive) return // Dart's stop won this race
                    emitVoiceEvent(mapOf("type" to "transcript", "text" to voiceTranscript("")))
                    restartRecognizerRun()
                }

                override fun onPartialResults(partialResults: Bundle?) {
                    val match = partialResults
                        ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?.firstOrNull()
                        ?: return
                    emitVoiceEvent(mapOf("type" to "transcript", "text" to voiceTranscript(match)))
                }

                override fun onEvent(eventType: Int, params: Bundle?) {}
            })
        }
    }

    private fun startRecognizerRun() {
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault())
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            // The native VoiceLogActivity's silence windows: a long think
            // mid-sentence must not cut the user off.
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 30000L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 30000L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS, 30000L)
        }
        speechRecognizer?.startListening(intent)
    }

    private fun restartRecognizerRun() {
        // A recognizer cannot be restarted from inside its own callback —
        // post it. Re-check the session flag when it runs: Dart may have
        // stopped in between.
        Handler(Looper.getMainLooper()).post {
            if (!voiceSessionActive) return@post
            try {
                initSpeechRecognizer()
                startRecognizerRun()
            } catch (e: Exception) {
                voiceSessionActive = false
                emitVoiceEvent(
                    mapOf(
                        "type" to "error",
                        "code" to "RESTART_FAILED",
                        "message" to (e.message ?: "Listening stopped unexpectedly."),
                        "text" to voiceTranscript(""),
                    )
                )
                destroySpeechRecognizer()
            }
        }
    }

    private fun destroySpeechRecognizer() {
        try {
            speechRecognizer?.destroy()
        } catch (_: Exception) {
        }
        speechRecognizer = null
    }

    private fun voiceErrorCode(error: Int): String = when (error) {
        SpeechRecognizer.ERROR_AUDIO -> "AUDIO"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "NO_MIC_PERMISSION"
        SpeechRecognizer.ERROR_NETWORK -> "NETWORK"
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "NETWORK_TIMEOUT"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "BUSY"
        SpeechRecognizer.ERROR_SERVER -> "SERVER"
        else -> "RECOGNIZER_$error"
    }

    private fun voiceErrorMessage(error: Int): String = when (error) {
        SpeechRecognizer.ERROR_AUDIO -> "Couldn't reach the microphone."
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "Tabs needs microphone access to listen."
        SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT ->
            "Speech recognition needs a connection right now."
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "The recognizer is busy — try again in a moment."
        SpeechRecognizer.ERROR_SERVER -> "The speech service had a problem."
        else -> "Listening stopped unexpectedly."
    }

    private fun startVoiceInput(result: MethodChannel.Result) {
        if (pendingVoiceResult != null) {
            result.error("IN_FLIGHT", "Voice input already in progress", null)
            return
        }
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
            )
            putExtra(RecognizerIntent.EXTRA_PROMPT, "Speak your note")
        }
        if (intent.resolveActivity(packageManager) == null) {
            result.error("NO_VOICE_APP", "No voice input app found on this device", null)
            return
        }
        pendingVoiceResult = result
        try {
            voiceLauncher.launch(intent)
        } catch (e: Exception) {
            pendingVoiceResult = null
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    // ── Round 54: calendar bridge (native CoachViewModel ports) ─────────
    // Every failure path returns a visible error code — never a silent
    // no-op and never a fabricated success (team lesson). ContentResolver
    // work runs off the main thread; results are delivered on it.

    private fun calendarPermissionStatusMap(): Map<String, Boolean> {
        val read = ContextCompat.checkSelfPermission(
            this, Manifest.permission.READ_CALENDAR
        ) == PackageManager.PERMISSION_GRANTED
        val write = ContextCompat.checkSelfPermission(
            this, Manifest.permission.WRITE_CALENDAR
        ) == PackageManager.PERMISSION_GRANTED
        return mapOf("read" to read, "write" to write)
    }

    /// Native CoachScreen.kt:89-113: at first approve, request
    /// WRITE_CALENDAR + READ_CALENDAR together; the result replays
    /// the pending approve on the Dart side. Same stuck-request
    /// discipline as the HC launcher: a stale in-flight request is
    /// superseded, never stacked.
    private fun requestCalendarPermissions(result: MethodChannel.Result) {
        val now = SystemClock.elapsedRealtime()
        val pending = pendingCalendarResult
        if (pending != null) {
            if (now - pendingCalendarSince < REQUEST_TIMEOUT_MS) {
                result.error(
                    "IN_FLIGHT",
                    "A calendar permission request is already in progress.",
                    null
                )
                return
            }
            try {
                pending.error("SUPERSEDED", "Superseded by a newer request.", null)
            } catch (_: Exception) {
            }
            pendingCalendarResult = null
        }
        if (!::calendarPermissionLauncher.isInitialized) {
            result.error("NO_LAUNCHER", "Permission launcher is not registered.", null)
            return
        }
        pendingCalendarResult = result
        pendingCalendarSince = now
        try {
            calendarPermissionLauncher.launch(
                arrayOf(
                    Manifest.permission.WRITE_CALENDAR,
                    Manifest.permission.READ_CALENDAR
                )
            )
        } catch (e: Exception) {
            pendingCalendarResult = null
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    private fun cancelPendingCalendarRequest(result: MethodChannel.Result) {
        val pending = pendingCalendarResult
        pendingCalendarResult = null
        if (pending != null) {
            try {
                pending.error("CANCELLED", "Request cancelled.", null)
            } catch (_: Exception) {
            }
        }
        result.success(true)
    }

    /// Writable calendars (CALENDAR_ACCESS_LEVEL >= 500), provider
    /// order — the candidate set native's insert selection considers
    /// (CoachViewModel.kt:782-818).
    private fun listWritableCalendars(result: MethodChannel.Result) {
        Thread {
            try {
                val calendars = queryWritableCalendars()
                runOnUiThread {
                    try {
                        result.success(calendars.map {
                            mapOf(
                                "id" to it.id,
                                "accountName" to it.accountName,
                                "accountType" to it.accountType,
                                "accessLevel" to it.accessLevel
                            )
                        })
                    } catch (_: Exception) {
                    }
                }
            } catch (e: Exception) {
                runOnUiThread {
                    try {
                        result.error("CALENDAR_LIST_FAILED", e.message, null)
                    } catch (_: Exception) {
                    }
                }
            }
        }.start()
    }

    private data class CalInfo(
        val id: Long,
        val accountName: String,
        val accountType: String,
        val accessLevel: Int
    )

    /// Native's inline calendar query (CoachViewModel.kt:789-815).
    ///
    /// Pass-2 fix (B-05): native caught query failures and continued
    /// with an empty candidate list, but mirroring that here made a
    /// provider failure indistinguishable from "genuinely no
    /// writable calendars": listWritableCalendars reported
    /// success([]) (its CALENDAR_LIST_FAILED path was unreachable)
    /// and insertCalendarEvent reported "noWritableCalendar" for a
    /// provider/permission failure. This now propagates instead: a
    /// thrown query rethrows and a null cursor throws, so callers
    /// complete with their failure codes (CALENDAR_LIST_FAILED /
    /// CALENDAR_INSERT_FAILED). An empty return means the provider
    /// answered and no calendar has access >= 500.
    private fun queryWritableCalendars(): List<CalInfo> {
        val projection = arrayOf(
            CalendarContract.Calendars._ID,
            CalendarContract.Calendars.ACCOUNT_NAME,
            CalendarContract.Calendars.ACCOUNT_TYPE,
            CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL
        )
        val candidates = mutableListOf<CalInfo>()
        val cursor = contentResolver.query(
            CalendarContract.Calendars.CONTENT_URI,
            projection, null, null, null
        ) ?: throw IllegalStateException(
            "Calendar provider returned no cursor for the calendars query."
        )
        cursor.use { cur ->
            val idCol = cur.getColumnIndex(CalendarContract.Calendars._ID)
            val accNameCol = cur.getColumnIndex(CalendarContract.Calendars.ACCOUNT_NAME)
            val accTypeCol = cur.getColumnIndex(CalendarContract.Calendars.ACCOUNT_TYPE)
            val accessCol = cur.getColumnIndex(CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL)
            while (cur.moveToNext()) {
                val id = if (idCol != -1) cur.getLong(idCol) else continue
                val accName = if (accNameCol != -1) cur.getString(accNameCol) ?: "" else ""
                val accType = if (accTypeCol != -1) cur.getString(accTypeCol) ?: "" else ""
                val access = if (accessCol != -1) cur.getInt(accessCol) else 0
                if (access >= 500) candidates.add(CalInfo(id, accName, accType, access))
            }
        }
        return candidates
    }

    /// Parses a coach-proposed date+time ("yyyy-MM-dd" plus
    /// "hh:mm a", falling back to "HH:mm") with non-lenient
    /// formatters, requiring the whole combined input to be
    /// consumed. Returns epoch milliseconds, or null when the pair
    /// does not parse — callers treat null as INVALID_ARGS
    /// (pass-2 B-06), never as "use now".
    private fun parseCalendarDateTime(date: String, timeStr: String): Long? {
        val combined = "$date $timeStr"
        for (pattern in listOf("yyyy-MM-dd hh:mm a", "yyyy-MM-dd HH:mm")) {
            try {
                val format = java.text.SimpleDateFormat(
                    pattern, java.util.Locale.US
                ).apply {
                    isLenient = false
                    timeZone = java.util.TimeZone.getDefault()
                }
                val pos = java.text.ParsePosition(0)
                val parsed = format.parse(combined, pos)
                if (parsed != null && pos.index == combined.length) {
                    return parsed.time
                }
            } catch (_: Exception) {
                // Try the next format.
            }
        }
        return null
    }

    /// Port of native `approveProposedCalendarEvent`
    /// (CoachViewModel.kt:778-908), minus its UI/persistence: returns
    /// "inserted", "noWritableCalendar", or "nullUri" so Dart can
    /// post native's exact outcome messages; a thrown failure comes
    /// back as CALENDAR_INSERT_FAILED (native's outer catch posts
    /// FriendlyErrors.coachCalendarAddFailure, which Dart mirrors).
    /// Pass-2 deviations (B-05/B-06): a writable-calendar query
    /// failure surfaces as CALENDAR_INSERT_FAILED (never
    /// "noWritableCalendar"), and a supplied-but-unparseable
    /// date/time aborts with INVALID_ARGS before any insert (never
    /// an event inserted at "now"); see below.
    private fun insertCalendarEvent(
        title: String?,
        date: String?,
        timeStr: String?,
        desc: String?,
        connectedEmail: String?,
        result: MethodChannel.Result
    ) {
        // Vera R54: a null/blank title must refuse, never insert an
        // untitled event and report "inserted".
        if (title.isNullOrBlank()) {
            result.error(
                "INVALID_ARGS",
                "Calendar event title must not be null or blank.",
                null
            )
            return
        }
        // Pass-2 fix (B-06): native silently kept a "now" start when
        // a supplied date/time could not be parsed, inserting a
        // 1-hour event at the current time and reporting "inserted".
        // A supplied-but-unparseable date/time now aborts with
        // INVALID_ARGS before any insert (Dart maps it to native's
        // existing coachCalendarAddFailureMessage). Blank treatment
        // mirrors deleteCalendarEvents (B-07): when BOTH date and
        // time are blank/absent, nothing was supplied, so native's
        // "now" default is kept; when exactly one is supplied, the
        // pair cannot form the proposed instant, so that counts as
        // supplied-but-unparseable and aborts too.
        val dateSupplied = !date.isNullOrBlank()
        val timeSupplied = !timeStr.isNullOrBlank()
        var suppliedStartMillis: Long? = null
        if (dateSupplied || timeSupplied) {
            suppliedStartMillis =
                if (dateSupplied && timeSupplied) {
                    parseCalendarDateTime(date!!, timeStr!!)
                } else {
                    null
                }
            if (suppliedStartMillis == null) {
                result.error(
                    "INVALID_ARGS",
                    "Calendar event date/time could not be parsed.",
                    null
                )
                return
            }
        }
        Thread {
            var failure: Exception? = null
            var outcome = "inserted"
            try {
                val targetEmail = connectedEmail ?: ""

                // 1. Best writable calendar (native inline logic —
                //    NOT the dead getBestWritableCalendarId helper).
                val candidates = queryWritableCalendars()
                val best = candidates.firstOrNull {
                    it.accountName.equals(targetEmail, ignoreCase = true)
                } ?: candidates.firstOrNull()

                if (best == null) {
                    outcome = "noWritableCalendar"
                } else {
                    // 2. Start time (native :830-851): a supplied
                    //    date+time was already parsed and validated
                    //    before this thread (B-06); only the
                    //    both-blank case keeps native's "now"
                    //    default.
                    val startMillis = suppliedStartMillis
                        ?: System.currentTimeMillis()
                    val endMillis = startMillis + 60 * 60 * 1000

                    // 3. Insert with native's field mapping and the
                    //    sync-adapter URI parameters (native :852-872).
                    val eventValues = ContentValues().apply {
                        put(CalendarContract.Events.DTSTART, startMillis)
                        put(CalendarContract.Events.DTEND, endMillis)
                        put(CalendarContract.Events.TITLE, title)
                        put(CalendarContract.Events.DESCRIPTION, desc ?: "")
                        put(CalendarContract.Events.CALENDAR_ID, best.id)
                        put(
                            CalendarContract.Events.EVENT_TIMEZONE,
                            java.util.TimeZone.getDefault().id
                        )
                    }
                    val eventUri = contentResolver.insert(
                        CalendarContract.Events.CONTENT_URI
                            .buildUpon()
                            .appendQueryParameter(
                                CalendarContract.CALLER_IS_SYNCADAPTER, "false"
                            )
                            .appendQueryParameter(
                                CalendarContract.Calendars.ACCOUNT_NAME,
                                best.accountName
                            )
                            .appendQueryParameter(
                                CalendarContract.Calendars.ACCOUNT_TYPE,
                                best.accountType
                            )
                            .build(),
                        eventValues
                    )
                    if (eventUri == null) outcome = "nullUri"
                }
            } catch (e: Exception) {
                failure = e
            }
            runOnUiThread {
                try {
                    val f = failure
                    if (f != null) {
                        result.error("CALENDAR_INSERT_FAILED", f.message, null)
                    } else {
                        result.success(outcome)
                    }
                } catch (_: Exception) {
                }
            }
        }.start()
    }

    /// Port of native `approveProposedCalendarDeleteEvent`
    /// (CoachViewModel.kt:941-1003), minus UI/persistence: TITLE = ?
    /// across ALL calendars, plus the parsed date's day window when
    /// a date is supplied. Returns the number of rows deleted.
    /// Pass-2 deviation (B-07): a non-blank date that cannot be
    /// parsed aborts with INVALID_ARGS before any delete (native
    /// swallowed the ParseException and deleted by title alone
    /// across all dates); a blank/absent date keeps the title-only
    /// delete — see below.
    private fun deleteCalendarEvents(
        title: String?,
        date: String?,
        result: MethodChannel.Result
    ) {
        // Vera R54: a null/blank title must refuse, never widen to a
        // delete for TITLE = '' (every empty-title event).
        if (title.isNullOrBlank()) {
            result.error(
                "INVALID_ARGS",
                "Calendar event title must not be null or blank.",
                null
            )
            return
        }
        // Pass-2 fix (B-07): native swallowed a date ParseException
        // and deleted by TITLE ALONE across all dates/calendars,
        // returning success. A non-blank date that cannot be parsed
        // now aborts with INVALID_ARGS before any delete runs. The
        // formatter is non-lenient and the whole input must be
        // consumed, so out-of-range dates (e.g. 2026-02-30) error
        // instead of rolling into a wrong-day scoped delete, and a
        // null parse result errors too. A blank/absent date keeps
        // the title-only delete: the Dart tag parser makes the date
        // segment optional (health_coach_screen.dart sets the date
        // only when the tag carries a second |-field), so a
        // dateless proposal the user approved is a deliberate
        // caller contract, matching native's title-only path.
        var dayStartMillis: Long? = null
        if (!date.isNullOrBlank()) {
            val format = java.text.SimpleDateFormat(
                "yyyy-MM-dd", java.util.Locale.US
            ).apply {
                isLenient = false
                timeZone = java.util.TimeZone.getDefault()
            }
            val pos = java.text.ParsePosition(0)
            val parsed = try {
                format.parse(date, pos)
            } catch (_: Exception) {
                null
            }
            if (parsed == null || pos.index != date.length) {
                result.error(
                    "INVALID_ARGS",
                    "Calendar event date must be a valid yyyy-MM-dd date.",
                    null
                )
                return
            }
            dayStartMillis = parsed.time
        }
        Thread {
            var failure: Exception? = null
            var rowsDeleted = 0
            try {
                var selection = "${CalendarContract.Events.TITLE} = ?"
                val selectionArgs = mutableListOf(title ?: "")
                val dayStart = dayStartMillis
                if (dayStart != null) {
                    val endOfDay = dayStart + 24 * 60 * 60 * 1000
                    selection += " AND ${CalendarContract.Events.DTSTART} >= ? AND ${CalendarContract.Events.DTSTART} < ?"
                    selectionArgs.add(dayStart.toString())
                    selectionArgs.add(endOfDay.toString())
                }
                rowsDeleted = contentResolver.delete(
                    CalendarContract.Events.CONTENT_URI,
                    selection,
                    selectionArgs.toTypedArray()
                )
            } catch (e: Exception) {
                failure = e
            }
            runOnUiThread {
                try {
                    val f = failure
                    if (f != null) {
                        result.error("CALENDAR_DELETE_FAILED", f.message, null)
                    } else {
                        result.success(rowsDeleted)
                    }
                } catch (_: Exception) {
                }
            }
        }.start()
    }

    /// Port of native `getUpcomingCalendarEvents`' query
    /// (CoachViewModel.kt:1461-1546), with the coach calendar read
    /// fix: the read runs over CalendarContract.Instances, NOT
    /// Events, so recurring series are expanded into the actual
    /// occurrences inside the window (an Events/DTSTART query can
    /// never surface a recurring occurrence whose series started
    /// earlier). The window stays bounded to the same period as
    /// before — from the earlier of local/UTC midnight today
    /// through local midnight + 15 days, passed as the Instances
    /// URI begin/end — never the full series. Each row returns the
    /// instance BEGIN as "dtstart", sorted BEGIN ascending; Dart
    /// formats the rows into native's exact context string.
    ///
    /// FAMILY EXCLUSION (founder standing rule): before the
    /// Instances query, the Calendars table is read and every
    /// calendar whose ACCOUNT_NAME is the family group calendar
    /// or whose CALENDAR_DISPLAY_NAME is "Family" is excluded via
    /// a CALENDAR_ID NOT IN filter IN THE QUERY ITSELF (skipped
    /// when the exclusion set is empty), so family events never
    /// reach Dart or any formatting.
    ///
    /// Error contract is unchanged: a SecurityException at any
    /// point means calendar permission is not granted and surfaces
    /// as a PERMISSION_DENIED error (takeover disclosures, audit
    /// P4 — Dart substitutes the permission-missing context, never
    /// "No events found."); any other failure surfaces as
    /// CALENDAR_READ_FAILED (Dart substitutes Juno's ruled guard
    /// strings). An empty success here
    /// must mean the calendar is genuinely empty, never
    /// "permission missing".
    private fun getUpcomingCalendarEvents(result: MethodChannel.Result) {
        Thread {
            val events = mutableListOf<Map<String, Any?>>()
            var permissionDenied = false
            try {
                val localMidnight = java.util.Calendar.getInstance().apply {
                    set(java.util.Calendar.HOUR_OF_DAY, 0)
                    set(java.util.Calendar.MINUTE, 0)
                    set(java.util.Calendar.SECOND, 0)
                    set(java.util.Calendar.MILLISECOND, 0)
                }.timeInMillis
                val utcMidnight =
                    java.util.Calendar.getInstance(
                        java.util.TimeZone.getTimeZone("UTC")
                    ).apply {
                        set(java.util.Calendar.HOUR_OF_DAY, 0)
                        set(java.util.Calendar.MINUTE, 0)
                        set(java.util.Calendar.SECOND, 0)
                        set(java.util.Calendar.MILLISECOND, 0)
                    }.timeInMillis
                val queryStart = minOf(localMidnight, utcMidnight)
                val queryEnd = localMidnight + 15 * 24 * 60 * 60 * 1000L

                try {
                // FAMILY EXCLUSION (founder standing rule): collect
                // the excluded calendar IDs first, so the Instances
                // query below can filter them out at calendar-ID
                // level, before any row is read or formatted.
                val excludedCalendarIds = mutableListOf<Long>()
                (contentResolver.query(
                    CalendarContract.Calendars.CONTENT_URI,
                    arrayOf(
                        CalendarContract.Calendars._ID,
                        CalendarContract.Calendars.ACCOUNT_NAME,
                        CalendarContract.Calendars.CALENDAR_DISPLAY_NAME
                    ),
                    null, null, null
                ) ?: throw IllegalStateException(
                    "Calendar provider returned no Calendars cursor"
                )).use { cursor ->
                    val idCol = cursor.getColumnIndex(CalendarContract.Calendars._ID)
                    val accNameCol =
                        cursor.getColumnIndex(CalendarContract.Calendars.ACCOUNT_NAME)
                    val displayNameCol = cursor.getColumnIndex(
                        CalendarContract.Calendars.CALENDAR_DISPLAY_NAME
                    )
                    while (cursor.moveToNext()) {
                        val accName =
                            if (accNameCol != -1) cursor.getString(accNameCol) else null
                        val displayName = if (displayNameCol != -1) {
                            cursor.getString(displayNameCol)
                        } else {
                            null
                        }
                        if (accName == "family01139464036508455009@group.calendar.google.com" ||
                            displayName == "Family"
                        ) {
                            if (idCol != -1) {
                                excludedCalendarIds.add(cursor.getLong(idCol))
                            }
                        }
                    }
                }

                // Instances query: the begin/end window is carried
                // in the URI path (required by the Instances table),
                // bounded to the same today + 15 days window above.
                val instancesUriBuilder =
                    CalendarContract.Instances.CONTENT_URI.buildUpon()
                android.content.ContentUris.appendId(
                    instancesUriBuilder, queryStart
                )
                android.content.ContentUris.appendId(
                    instancesUriBuilder, queryEnd
                )
                val instanceProjection = arrayOf(
                    CalendarContract.Instances.TITLE,
                    CalendarContract.Instances.BEGIN,
                    CalendarContract.Instances.ALL_DAY
                )
                val instanceSelection: String?
                val instanceSelectionArgs: Array<String>?
                if (excludedCalendarIds.isEmpty()) {
                    instanceSelection = null
                    instanceSelectionArgs = null
                } else {
                    val placeholders =
                        excludedCalendarIds.joinToString(", ") { "?" }
                    instanceSelection =
                        "${CalendarContract.Instances.CALENDAR_ID} NOT IN ($placeholders)"
                    instanceSelectionArgs = excludedCalendarIds
                        .map { it.toString() }
                        .toTypedArray()
                }
                    (contentResolver.query(
                        instancesUriBuilder.build(),
                        instanceProjection,
                        instanceSelection,
                        instanceSelectionArgs,
                        "${CalendarContract.Instances.BEGIN} ASC"
                    ) ?: throw IllegalStateException(
                        "Calendar provider returned no Instances cursor"
                    )).use { cursor ->
                        val titleCol = cursor.getColumnIndex(CalendarContract.Instances.TITLE)
                        val beginCol = cursor.getColumnIndex(CalendarContract.Instances.BEGIN)
                        val allDayCol = cursor.getColumnIndex(CalendarContract.Instances.ALL_DAY)
                        if (titleCol != -1 && beginCol != -1) {
                            while (cursor.moveToNext()) {
                                events.add(
                                    mapOf(
                                        "title" to cursor.getString(titleCol),
                                        "dtstart" to cursor.getLong(beginCol),
                                        "allDay" to (allDayCol != -1 && cursor.getInt(allDayCol) == 1)
                                    )
                                )
                            }
                        }
                    }
                } catch (_: SecurityException) {
                    // P4 (see function doc): permission is missing —
                    // do NOT fall through to an empty-list success.
                    permissionDenied = true
                } catch (_: Exception) {
                    // B-10: a non-Security query failure must NOT fall
                    // through to an empty-list success (Dart renders that
                    // as "No events found.", a false signal). Mirror the
                    // outer catch: signal CALENDAR_READ_FAILED so Dart
                    // substitutes "Calendar events are unavailable
                    // right now."
                    runOnUiThread {
                        try {
                            result.error(
                                "CALENDAR_READ_FAILED",
                                "Could not read calendar events.",
                                null
                            )
                        } catch (_: Exception) {
                        }
                    }
                    return@Thread
                }
            } catch (_: Exception) {
                // Native's outer catch returns the "unavailable"
                // string; the bridge signals that with an error code
                // and Dart substitutes native's exact string.
                runOnUiThread {
                    try {
                        result.error(
                            "CALENDAR_READ_FAILED",
                            "Could not read calendar events.",
                            null
                        )
                    } catch (_: Exception) {
                    }
                }
                return@Thread
            }
            if (permissionDenied) {
                runOnUiThread {
                    try {
                        result.error(
                            "PERMISSION_DENIED",
                            "Calendar permission is not granted.",
                            null
                        )
                    } catch (_: Exception) {
                    }
                }
                return@Thread
            }
            runOnUiThread {
                try {
                    result.success(events)
                } catch (_: Exception) {
                }
            }
        }.start()
    }

    /// Appointment backfill (Dec 2026): reads events in an explicit
    /// time window whose title matches EXACTLY (case-insensitively),
    /// optionally on one named calendar.
    ///
    /// This is a narrow, user-driven read, not the coach's ambient
    /// context: it runs only from an approved backfill proposal, it
    /// returns ONLY rows whose title equals the one the user named,
    /// and it reads the named calendar even when that calendar is the
    /// family one (which `getUpcomingCalendarEvents` excludes by the
    /// founder standing rule), because the user asked for that
    /// calendar by name. With no calendarName the family exclusion
    /// still applies, so a careless read cannot widen into family
    /// events.
    ///
    /// Failure discipline matches the upcoming read: a SecurityException
    /// is PERMISSION_DENIED and any other failure is
    /// CALENDAR_READ_FAILED. Neither ever falls through to an empty
    /// list, which would read as "no appointments found".
    private fun queryCalendarEventsInRange(
        result: MethodChannel.Result,
        title: String?,
        calendarName: String?,
        startMs: Long,
        endMs: Long
    ) {
        val wanted = title?.trim()
        if (wanted.isNullOrEmpty() || endMs <= startMs) {
            runOnUiThread {
                try {
                    result.error(
                        "INVALID_ARGS",
                        "A title and a forward time window are required.",
                        null
                    )
                } catch (_: Exception) {
                }
            }
            return
        }
        Thread {
            val events = mutableListOf<Map<String, Any?>>()
            var permissionDenied = false
            try {
                val named = calendarName?.trim()
                // When the user named a calendar, restrict to it. When
                // they did not, keep the family exclusion.
                val includedCalendarIds = mutableListOf<Long>()
                val excludedCalendarIds = mutableListOf<Long>()
                val calendarNames = mutableMapOf<Long, String?>()
                try {
                    (contentResolver.query(
                        CalendarContract.Calendars.CONTENT_URI,
                        arrayOf(
                            CalendarContract.Calendars._ID,
                            CalendarContract.Calendars.ACCOUNT_NAME,
                            CalendarContract.Calendars.CALENDAR_DISPLAY_NAME
                        ),
                        null, null, null
                    ) ?: throw IllegalStateException(
                        "Calendar provider returned no Calendars cursor"
                    )).use { cursor ->
                        val idCol =
                            cursor.getColumnIndex(CalendarContract.Calendars._ID)
                        val accNameCol = cursor.getColumnIndex(
                            CalendarContract.Calendars.ACCOUNT_NAME
                        )
                        val displayNameCol = cursor.getColumnIndex(
                            CalendarContract.Calendars.CALENDAR_DISPLAY_NAME
                        )
                        while (cursor.moveToNext()) {
                            if (idCol == -1) continue
                            val id = cursor.getLong(idCol)
                            val accName =
                                if (accNameCol != -1) cursor.getString(accNameCol) else null
                            val displayName = if (displayNameCol != -1) {
                                cursor.getString(displayNameCol)
                            } else {
                                null
                            }
                            calendarNames[id] = displayName
                            if (named != null && named.isNotEmpty()) {
                                if (displayName != null &&
                                    displayName.equals(named, ignoreCase = true)
                                ) {
                                    includedCalendarIds.add(id)
                                }
                            } else if (
                                accName == "family01139464036508455009@group.calendar.google.com" ||
                                displayName == "Family"
                            ) {
                                excludedCalendarIds.add(id)
                            }
                        }
                    }
                    if (named != null && named.isNotEmpty() &&
                        includedCalendarIds.isEmpty()
                    ) {
                        runOnUiThread {
                            try {
                                result.error(
                                    "CALENDAR_NOT_FOUND",
                                    "No calendar is named that.",
                                    null
                                )
                            } catch (_: Exception) {
                            }
                        }
                        return@Thread
                    }

                    val builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
                    android.content.ContentUris.appendId(builder, startMs)
                    android.content.ContentUris.appendId(builder, endMs)
                    val projection = arrayOf(
                        CalendarContract.Instances.TITLE,
                        CalendarContract.Instances.BEGIN,
                        CalendarContract.Instances.END,
                        CalendarContract.Instances.ALL_DAY,
                        CalendarContract.Instances.CALENDAR_ID
                    )
                    val ids = if (includedCalendarIds.isNotEmpty()) {
                        includedCalendarIds
                    } else {
                        excludedCalendarIds
                    }
                    val selection: String?
                    val selectionArgs: Array<String>?
                    if (ids.isEmpty()) {
                        selection = null
                        selectionArgs = null
                    } else {
                        val placeholders = ids.joinToString(", ") { "?" }
                        val op = if (includedCalendarIds.isNotEmpty()) "IN" else "NOT IN"
                        selection =
                            "${CalendarContract.Instances.CALENDAR_ID} $op ($placeholders)"
                        selectionArgs = ids.map { it.toString() }.toTypedArray()
                    }
                    (contentResolver.query(
                        builder.build(),
                        projection,
                        selection,
                        selectionArgs,
                        "${CalendarContract.Instances.BEGIN} ASC"
                    ) ?: throw IllegalStateException(
                        "Calendar provider returned no Instances cursor"
                    )).use { cursor ->
                        val titleCol =
                            cursor.getColumnIndex(CalendarContract.Instances.TITLE)
                        val beginCol =
                            cursor.getColumnIndex(CalendarContract.Instances.BEGIN)
                        val endCol =
                            cursor.getColumnIndex(CalendarContract.Instances.END)
                        val allDayCol =
                            cursor.getColumnIndex(CalendarContract.Instances.ALL_DAY)
                        val calendarCol = cursor.getColumnIndex(
                            CalendarContract.Instances.CALENDAR_ID
                        )
                        if (titleCol != -1 && beginCol != -1) {
                            while (cursor.moveToNext()) {
                                val rowTitle = cursor.getString(titleCol)
                                // Exact title match only: the user named
                                // the event, and a looser match would pull
                                // in events they did not ask about.
                                if (rowTitle == null ||
                                    !rowTitle.trim().equals(wanted, ignoreCase = true)
                                ) {
                                    continue
                                }
                                val calendarId =
                                    if (calendarCol != -1) cursor.getLong(calendarCol) else -1L
                                events.add(
                                    mapOf(
                                        "title" to rowTitle,
                                        "dtstart" to cursor.getLong(beginCol),
                                        "dtend" to if (endCol != -1 && !cursor.isNull(endCol)) {
                                            cursor.getLong(endCol)
                                        } else {
                                            null
                                        },
                                        "allDay" to (allDayCol != -1 && cursor.getInt(allDayCol) == 1),
                                        "calendarName" to calendarNames[calendarId]
                                    )
                                )
                            }
                        }
                    }
                } catch (_: SecurityException) {
                    permissionDenied = true
                } catch (_: Exception) {
                    runOnUiThread {
                        try {
                            result.error(
                                "CALENDAR_READ_FAILED",
                                "Could not read calendar events.",
                                null
                            )
                        } catch (_: Exception) {
                        }
                    }
                    return@Thread
                }
            } catch (_: Exception) {
                runOnUiThread {
                    try {
                        result.error(
                            "CALENDAR_READ_FAILED",
                            "Could not read calendar events.",
                            null
                        )
                    } catch (_: Exception) {
                    }
                }
                return@Thread
            }
            if (permissionDenied) {
                runOnUiThread {
                    try {
                        result.error(
                            "PERMISSION_DENIED",
                            "Calendar permission is not granted.",
                            null
                        )
                    } catch (_: Exception) {
                    }
                }
                return@Thread
            }
            runOnUiThread {
                try {
                    result.success(events)
                } catch (_: Exception) {
                }
            }
        }.start()
    }
}
