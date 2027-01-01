package com.notel.notel.playground.flutter

import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import androidx.activity.result.ActivityResultLauncher
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.lifecycle.Lifecycle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.URL
import javax.net.ssl.HttpsURLConnection

/**
 * Foreground Activity-only staging Steps permission prompt. The normal
 * HealthConnectBridgePlugin remains blocked for the red package. No records,
 * aggregates, source checks, background workers, uploads or provider calls.
 */
internal class StagingHealthPermissionPrompt(private val activity: MainActivity) {
    companion object {
        const val CHANNEL = "com.notel.notel.staging/health_permission_prompt"
        private const val PACKAGE = "com.notel.notel.staging"
        private const val STEPS = "android.permission.health.READ_STEPS"
        private const val ORIGIN_META = "tabs_staging_health_prompt_origin"
        private const val CANDIDATE_META = "tabs_staging_health_prompt_candidate"
        private const val MAX_RESPONSE_BYTES = 4096
        private val UUID = Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
        private val HOST = Regex("^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$")
    }

    private class Pending(
        var result: MethodChannel.Result?,
        val expiresAt: Long
    ) {
        var launched = false
        var cancelled = false
        var outcome: String? = null
    }

    private val main = Handler(Looper.getMainLooper())
    private var launcher: ActivityResultLauncher<Set<String>>? = null
    private var pending: Pending? = null
    private var channel: MethodChannel? = null

    /** Register only on the visible Activity, never on a headless engine. */
    fun register() {
        if (activity.packageName != PACKAGE) return
        launcher = activity.activityResultRegistry.register(
            "tabs_staging_steps_permission_prompt",
            PermissionController.createRequestPermissionResultContract()
        ) { granted: Set<String> ->
            val current = pending ?: return@register
            if (current.cancelled) {
                pending = null
                return@register
            }
            // Return only grant/denial, never the grant list or record data.
            current.outcome = if (granted == setOf(STEPS)) "granted" else "denied"
            main.post { deliverIfResumed() }
        }
    }

    fun install(messenger: BinaryMessenger) {
        if (activity.packageName != PACKAGE) return
        channel = MethodChannel(messenger, CHANNEL).also { method ->
            method.setMethodCallHandler { call, result ->
                when (call.method) {
                    "available" -> result.success(readyOrigin() != null)
                    "requestStepsPermission" -> request(call.arguments, result)
                    "cancel" -> { cancel(); result.success(null) }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun resumed(): Boolean =
        activity.lifecycle.currentState == Lifecycle.State.RESUMED &&
            !activity.isFinishing && !activity.isDestroyed

    /** Default staging has no health permission and no candidate metadata.
     * Even a future manifest accident with extra grants must fail closed. */
    @Suppress("DEPRECATION")
    private fun readyOrigin(): String? {
        if (activity.packageName != PACKAGE || launcher == null || !resumed()) return null
        return try {
            val pm = activity.packageManager
            val info = pm.getApplicationInfo(PACKAGE, PackageManager.GET_META_DATA)
            val meta = info.metaData ?: return null
            if (!meta.getBoolean(CANDIDATE_META, false)) return null
            val permissions = pm.getPackageInfo(PACKAGE, PackageManager.GET_PERMISSIONS)
                .requestedPermissions.orEmpty().toSet()
            if (permissions.filter { it.startsWith("android.permission.health.") }.toSet() != setOf(STEPS) ||
                "android.permission.READ_CALENDAR" in permissions ||
                "android.permission.WRITE_CALENDAR" in permissions) return null
            val origin = meta.getString(ORIGIN_META) ?: return null
            val host = origin.removePrefix("https://")
            if (!origin.startsWith("https://") || host.length > 253 || !HOST.matches(host) ||
                host in setOf("api.jottracker.com", "jottracker.com", "www.jottracker.com") ||
                origin != "https://$host") return null
            if (HealthConnectClient.getSdkStatus(activity) != HealthConnectClient.SDK_AVAILABLE) return null
            origin
        } catch (_: Exception) {
            null
        }
    }

    private fun request(arguments: Any?, result: MethodChannel.Result) {
        val origin = readyOrigin()
        val args = arguments as? Map<*, *>
        val lease = args?.get("lease_id") as? String
        val token = args?.get("token") as? String
        val generation = args?.get("generation")
        val expiry = args?.get("expires_at_ms")
        val now = System.currentTimeMillis()
        if (origin == null || pending != null || args == null ||
            args.keys != setOf("lease_id", "token", "generation", "expires_at_ms") ||
            lease == null || !UUID.matches(lease) || token.isNullOrBlank() || token.length > 8192 ||
            (generation !is Int && generation !is Long) || (generation as Number).toLong() <= 0 ||
            (expiry !is Int && expiry !is Long) || (expiry as Number).toLong() <= now ||
            expiry.toLong() > now + 60000L) {
            result.success("unavailable")
            return
        }
        val current = Pending(result, expiry.toLong())
        pending = current
        // No logging, redirects, custom TLS handling, token storage or retry.
        // Native independently consumes the lease with the same bearer at
        // the manifest-pinned stage origin before the OS dialog can launch.
        Thread {
            val allowed = consume(origin, lease, token, generation.toLong(), expiry.toLong())
            main.post {
                if (pending !== current || current.cancelled) return@post
                if (!allowed || readyOrigin() != origin || System.currentTimeMillis() >= current.expiresAt) {
                    finish(current, "unavailable")
                    return@post
                }
                try {
                    current.launched = true
                    launcher!!.launch(setOf(STEPS))
                } catch (_: Exception) {
                    finish(current, "unavailable")
                }
            }
        }.start()
    }

    private fun consume(origin: String, lease: String, token: String, generation: Long, expiry: Long): Boolean {
        var connection: HttpsURLConnection? = null
        return try {
            val conn = URL("$origin/api/staging-health/permission-lease/consume")
                .openConnection() as HttpsURLConnection
            connection = conn
            conn.instanceFollowRedirects = false
            conn.connectTimeout = 6000
            conn.readTimeout = 6000
            conn.requestMethod = "POST"
            conn.doOutput = true
            conn.setRequestProperty("Authorization", "Bearer $token")
            conn.setRequestProperty("Content-Type", "application/json")
            conn.setRequestProperty("Accept", "application/json")
            val body = JSONObject().put("lease_id", lease).toString().toByteArray(Charsets.UTF_8)
            conn.setFixedLengthStreamingMode(body.size)
            conn.outputStream.use { it.write(body) }
            if (conn.responseCode != 200) return false
            val bytes = ByteArrayOutputStream()
            conn.inputStream.use { input ->
                val buffer = ByteArray(1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    if (bytes.size() + n > MAX_RESPONSE_BYTES) return false
                    bytes.write(buffer, 0, n)
                }
            }
            val json = JSONObject(bytes.toString("UTF-8"))
            val gen = json.opt("generation")
            val expires = json.opt("expires_at_ms")
            json.keys().asSequence().toSet() == setOf(
                "mode", "generation", "permission", "lease_id", "expires_at_ms",
                "os_permission_authorized", "health_reads_authorized",
                "health_import_authorized", "health_ai_authorized"
            ) && json.opt("mode") == "permission_prompt_only" &&
                json.opt("permission") == STEPS && json.opt("lease_id") == lease &&
                (gen is Int || gen is Long) && (gen as Number).toLong() == generation &&
                (expires is Int || expires is Long) && (expires as Number).toLong() == expiry &&
                expiry > System.currentTimeMillis() &&
                json.opt("os_permission_authorized") == true &&
                json.opt("health_reads_authorized") == false &&
                json.opt("health_import_authorized") == false &&
                json.opt("health_ai_authorized") == false
        } catch (_: Exception) {
            false
        } finally {
            connection?.disconnect()
        }
    }

    /** A real system permission Activity can temporarily pause this one.
     * Deliver only once it is visibly resumed; discard cancelled Results. */
    fun deliverIfResumed() {
        val current = pending ?: return
        val outcome = current.outcome ?: return
        if (resumed()) finish(current, if (current.cancelled) "cancelled" else outcome)
    }

    fun onStop() {
        // No background network completion can launch a permission prompt.
        // The one expected OS dialog may pause/stop us; the Flutter owner
        // checks again after return, and dismiss/logout cancels the result.
        val current = pending ?: return
        if (!current.launched) cancel()
    }

    fun cancel() {
        val current = pending ?: return
        current.cancelled = true
        current.result?.success("cancelled")
        current.result = null
        // Do not allow a second dialog until the previous Activity result
        // returns. An OS-level grant may persist but no app data path opens.
        if (!current.launched || current.outcome != null) pending = null
    }

    private fun finish(current: Pending, outcome: String) {
        if (pending !== current) return
        pending = null
        current.result?.success(outcome)
        current.result = null
    }

    fun destroy() {
        cancel()
        pending = null
        channel?.setMethodCallHandler(null)
        channel = null
        launcher?.unregister()
        launcher = null
    }
}
